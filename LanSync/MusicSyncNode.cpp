#include "MusicSyncNode.h"

#include "lan_sync.h"
#include "../Utils/Utils.h"
#include "../TinyJS/utils/base64.h"
#include "../MPlayer/MediaLibrary.h"
#include "../MPlayer/Playlist.h"
#include "../Utils/rapidjson.h"
#include "../MediaTags/MediaTags.h"
#include "../LyricsLib/CurrentLyrics.h"
#include "../LyricsLib/LyricsSearch.h"

#include "mbedtls/sha256.h"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <unordered_map>
#include <vector>

/**
 * 桌面 ContentProvider：从 CMediaLibrary 导出
 * music_tracks / playlists / playlist_tracks / ratings / favorites /
 * play_history / lyrics 快照；apply 另接收手机推送的 lyrics / covers。
 * payload v1 字段见 docs/lan-sync-integration.md。
 */

namespace {

int64_t mediaUpdatedAtMs(const MediaPtr &m) {
    time_t t = m->timePlayed > m->timeAdded ? m->timePlayed : m->timeAdded;
    if (t <= 0) {
        t = m->timeAdded;
    }
    return (int64_t)t * 1000;
}

/** 将可能非 UTF-8 的标签清洗成可写入 JSON 的字节（非法序列替换为 '?'）。 */
std::string sanitizeUtf8(const std::string &in) {
    std::string out;
    out.reserve(in.size());
    const unsigned char *p = reinterpret_cast<const unsigned char *>(in.data());
    size_t i = 0;
    const size_t n = in.size();
    while (i < n) {
        unsigned char c = p[i];
        if (c <= 0x7F) {
            out.push_back(static_cast<char>(c == 0 ? '?' : c));
            ++i;
            continue;
        }
        size_t need = 0;
        if ((c & 0xE0) == 0xC0) {
            need = 2;
        } else if ((c & 0xF0) == 0xE0) {
            need = 3;
        } else if ((c & 0xF8) == 0xF0) {
            need = 4;
        } else {
            out.push_back('?');
            ++i;
            continue;
        }
        if (i + need > n) {
            out.push_back('?');
            break;
        }
        bool ok = true;
        for (size_t j = 1; j < need; ++j) {
            if ((p[i + j] & 0xC0) != 0x80) {
                ok = false;
                break;
            }
        }
        if (!ok) {
            out.push_back('?');
            ++i;
            continue;
        }
        out.append(in, i, need);
        i += need;
    }
    return out;
}

void writeEscaped(RapidjsonWriter &w, const char *key, const std::string &value) {
    w.Key(key);
    std::string clean = sanitizeUtf8(value);
    w.String(clean.c_str(), (rapidjson::SizeType)clean.size());
}

bool isSupportedAlbumArtExt(cstr_t name) {
    cstr_t ext = strrchr(name, '.');
    if (!ext) {
        return false;
    }
    static cstr_t kExts[] = { ".jpg", ".jpeg", ".png", ".gif", ".bmp" };
    for (auto *e : kExts) {
        if (strcasecmp(ext, e) == 0) {
            return true;
        }
    }
    return false;
}

/**
 * 在歌曲目录查找外置封面（不读内嵌图）。
 * 优先级：专辑名 / Artist - Album / 歌曲同名 / Folder / 目录内少量其它图。
 */
std::string resolveExternalAlbumArtPath(const MediaPtr &m) {
    if (!m || m->url.empty() || !isFileExist(m->url.c_str())) {
        return {};
    }
    std::string dir = fileGetPath(m->url.c_str());
    FileFind find;
    if (!find.openDir(dir.c_str())) {
        return {};
    }
    std::string artistAlbum = m->artist;
    if (!m->album.empty()) {
        if (!m->artist.empty()) {
            artistAlbum = m->artist + " - " + m->album;
        } else {
            artistAlbum = m->album;
        }
    }
    if (artistAlbum.empty()) {
        artistAlbum = fileGetTitle(m->url.c_str());
    }
    std::string artistAlbumSafe = fileNameFilterInvalidChars(artistAlbum.c_str());
    std::string songTitle = fileGetTitle(m->url.c_str());
    std::string songTitleSafe = fileNameFilterInvalidChars(songTitle.c_str());

    VecStrings preferred;
    VecStrings others;
    int fileCount = 0;
    while (find.findNext()) {
        if (find.isCurDir()) {
            continue;
        }
        fileCount++;
        if (!isSupportedAlbumArtExt(find.getCurName())) {
            continue;
        }
        std::string path = dir + find.getCurName();
        std::string title = fileGetTitle(find.getCurName());
        if ((!m->album.empty() && strcasecmp(title.c_str(), m->album.c_str()) == 0) ||
            strcasecmp(title.c_str(), artistAlbum.c_str()) == 0 ||
            strcasecmp(title.c_str(), artistAlbumSafe.c_str()) == 0 ||
            strcasecmp(title.c_str(), songTitle.c_str()) == 0 ||
            strcasecmp(title.c_str(), songTitleSafe.c_str()) == 0 ||
            strcasecmp(title.c_str(), "Folder") == 0 ||
            strcasecmp(title.c_str(), "cover") == 0 ||
            strcasecmp(title.c_str(), "front") == 0) {
            preferred.push_back(path);
        } else {
            others.push_back(path);
        }
    }
    if (!preferred.empty()) {
        return preferred.front();
    }
    if (fileCount < 60 && !others.empty()) {
        return others.front();
    }
    return {};
}

void writeTrackEntity(RapidjsonWriter &w, const MediaPtr &m) {
    w.StartObject();
    w.Key("collection");
    w.String("music_tracks");
    w.Key("entity_id");
    std::string eid = std::to_string(m->ID);
    w.String(eid.c_str(), (rapidjson::SizeType)eid.size());

    w.Key("payload");
    w.StartObject();
    writeEscaped(w, "title", m->title);
    writeEscaped(w, "artist", m->artist);
    writeEscaped(w, "album", m->album);
    writeEscaped(w, "album_artist", m->artist);
    w.Key("duration");
    w.Int(m->duration);
    w.Key("track_no");
    w.Int(m->trackNumb > 0 ? m->trackNumb : 0);
    w.Key("year");
    w.Int(m->year);
    writeEscaped(w, "genre", m->genre);
    writeEscaped(w, "source_path", m->url);
    w.Key("file_size");
    w.Uint64(m->fileSize);
    w.Key("added_at");
    w.Int64(m->timeAdded > 0 ? (int64_t)m->timeAdded * 1000 : 0);
    // 桌面 rating 0–500 → 归一到 0–5 整数，便于鸿蒙端直接存
    w.Key("rating");
    w.Int((int)((m->rating + 50) / 100));
    w.Key("play_count");
    w.Int(m->countPlayed);
    w.Key("deleted");
    w.Bool(m->isFileDeleted);
    // 优先用短且稳定的 media:{id}，避免 path: 超长/编码问题导致 file_stat 对不上。
    // 内容 sha256 不在快照里算：等客户端请求传文件时由 file_stat/prepare 再算。
    std::string fileId = std::string("media:") + std::to_string(m->ID);
    writeEscaped(w, "file_id", fileId);
    std::string coverPath = resolveExternalAlbumArtPath(m);
    if (!coverPath.empty()) {
        writeEscaped(w, "cover_file_id", std::string("cover:") + eid);
    }
    w.EndObject();

    w.Key("updated_at");
    w.Int64(mediaUpdatedAtMs(m));
    w.EndObject();
}

int64_t playlistUpdatedAtMs(const PlaylistBrief &brief) {
    return brief.timeModified > 0 ? (int64_t)brief.timeModified * 1000 : 0;
}

void writePlaylistEntity(RapidjsonWriter &w, const PlaylistBrief &brief) {
    w.StartObject();
    w.Key("collection");
    w.String("music_playlists");
    w.Key("entity_id");
    std::string eid = std::to_string(brief.id);
    w.String(eid.c_str(), (rapidjson::SizeType)eid.size());

    w.Key("payload");
    w.StartObject();
    writeEscaped(w, "name", brief.name);
    w.Key("rating");
    w.Int((int)((brief.rating + 50) / 100));
    w.Key("deleted");
    w.Bool(false);
    w.EndObject();

    w.Key("updated_at");
    w.Int64(playlistUpdatedAtMs(brief));
    w.EndObject();
}

void writePlaylistTrackEntity(RapidjsonWriter &w, int playlistId, int trackId, int position,
                              int64_t updatedAtMs) {
    w.StartObject();
    w.Key("collection");
    w.String("music_playlist_tracks");
    w.Key("entity_id");
    std::string eid = std::to_string(playlistId) + ":" + std::to_string(trackId);
    w.String(eid.c_str(), (rapidjson::SizeType)eid.size());

    w.Key("payload");
    w.StartObject();
    writeEscaped(w, "playlist_id", std::to_string(playlistId));
    writeEscaped(w, "track_id", std::to_string(trackId));
    w.Key("position");
    w.Int(position);
    w.Key("deleted");
    w.Bool(false);
    w.EndObject();

    w.Key("updated_at");
    w.Int64(updatedAtMs);
    w.EndObject();
}

/** 桌面 rating 0–500 → 0–5。 */
int normalizedRating(const MediaPtr &m) {
    if (!m) {
        return 0;
    }
    return (int)((m->rating + 50) / 100);
}

/**
 * 桌面暂无独立收藏字段：把评分 ≥4 星（rating≥400）导出为收藏。
 * 鸿蒙端本地收藏仍可单独维护；双向正式收藏字段后续再补。
 */
bool mediaExportsAsFavorite(const MediaPtr &m) {
    return m && m->rating >= 400;
}

void writeRatingEntity(RapidjsonWriter &w, const MediaPtr &m) {
    w.StartObject();
    w.Key("collection");
    w.String("music_ratings");
    w.Key("entity_id");
    std::string eid = std::to_string(m->ID);
    w.String(eid.c_str(), (rapidjson::SizeType)eid.size());

    w.Key("payload");
    w.StartObject();
    w.Key("rating");
    w.Int(normalizedRating(m));
    w.Key("deleted");
    w.Bool(false);
    w.EndObject();

    w.Key("updated_at");
    w.Int64(mediaUpdatedAtMs(m));
    w.EndObject();
}

void writeFavoriteEntity(RapidjsonWriter &w, const MediaPtr &m) {
    w.StartObject();
    w.Key("collection");
    w.String("music_favorites");
    w.Key("entity_id");
    std::string eid = std::to_string(m->ID);
    w.String(eid.c_str(), (rapidjson::SizeType)eid.size());

    w.Key("payload");
    w.StartObject();
    w.Key("favorite");
    w.Bool(true);
    w.Key("deleted");
    w.Bool(false);
    w.EndObject();

    w.Key("updated_at");
    w.Int64(mediaUpdatedAtMs(m));
    w.EndObject();
}

std::vector<MediaPtr> sortedLibraryMedias(CMediaLibrary *lib) {
    PlaylistPtr all = lib->getAll();
    VecMediaPtrs medias = all ? all->getAll() : VecMediaPtrs{};
    std::vector<MediaPtr> sorted;
    sorted.reserve(medias.size());
    for (const auto &m : medias) {
        if (!m || m->ID < 0 || m->isFileDeleted) {
            continue;
        }
        sorted.push_back(m);
    }
    std::sort(sorted.begin(), sorted.end(), [](const MediaPtr &a, const MediaPtr &b) {
        return a->ID < b->ID;
    });
    return sorted;
}

size_t clampSnapshotLimit(size_t limit) {
    if (limit == 0) {
        return 500;
    }
    if (limit > 1000) {
        return 1000;
    }
    return limit;
}

/** 解析 `prefix:id` / 纯数字游标，失败返回 fallback。 */
int parseNumericCursor(const char *cursor, int fallback = -1) {
    if (!cursor || !cursor[0]) {
        return fallback;
    }
    const char *idPart = cursor;
    const char *colon = std::strrchr(cursor, ':');
    if (colon && colon[1]) {
        idPart = colon + 1;
    }
    try {
        return std::stoi(idPart);
    } catch (...) {
        return fallback;
    }
}

int64_t parseInt64Cursor(const char *cursor, int64_t fallback = -1) {
    if (!cursor || !cursor[0]) {
        return fallback;
    }
    const char *idPart = cursor;
    const char *colon = std::strrchr(cursor, ':');
    if (colon && colon[1]) {
        idPart = colon + 1;
    }
    try {
        return std::stoll(idPart);
    } catch (...) {
        return fallback;
    }
}

/** 解析 `music_playlist_tracks:{playlistId}:{trackId}`。 */
bool parsePlaylistTrackCursor(const char *cursor, int &outPlaylistId, int &outTrackId) {
    outPlaylistId = -1;
    outTrackId = -1;
    if (!cursor || !cursor[0]) {
        return false;
    }
    std::string text = cursor;
    const std::string prefix = "music_playlist_tracks:";
    if (text.rfind(prefix, 0) == 0) {
        text = text.substr(prefix.size());
    }
    const auto colon = text.find(':');
    if (colon == std::string::npos) {
        return false;
    }
    try {
        outPlaylistId = std::stoi(text.substr(0, colon));
        outTrackId = std::stoi(text.substr(colon + 1));
        return true;
    } catch (...) {
        return false;
    }
}

int allocSnapshotJson(RapidjsonWriter & /*w*/, rapidjson::StringBuffer &buf, char **out_json) {
    *out_json = lansync_alloc_string(buf.GetString());
    if (!*out_json) {
        ERR_LOG1("LanSync read_snapshot alloc failed size=%zu", (size_t)buf.GetSize());
        return -1;
    }
    return 0;
}

int writeEmptySnapshot(char **out_json) {
    *out_json = lansync_alloc_string("{\"items\":[],\"next_cursor\":null,\"done\":true}");
    return *out_json ? 0 : -1;
}

int readSnapshotTracks(CMediaLibrary *lib, const char *cursor, size_t limit, char **out_json) {
    std::vector<MediaPtr> sorted = sortedLibraryMedias(lib);

    const int afterId = parseNumericCursor(cursor, -1);
    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("items");
    w.StartArray();

    size_t written = 0;
    int lastId = afterId;
    for (const auto &m : sorted) {
        if (m->ID <= afterId) {
            continue;
        }
        writeTrackEntity(w, m);
        lastId = m->ID;
        ++written;
        if (written >= limit) {
            break;
        }
    }
    w.EndArray();

    bool done = true;
    if (written >= limit) {
        for (const auto &m : sorted) {
            if (m->ID > lastId) {
                done = false;
                break;
            }
        }
    }
    w.Key("next_cursor");
    if (done || written == 0) {
        w.Null();
    } else {
        std::string next = std::string("music_tracks:") + std::to_string(lastId);
        w.String(next.c_str(), (rapidjson::SizeType)next.size());
    }
    w.Key("done");
    w.Bool(done);
    w.EndObject();
    return allocSnapshotJson(w, buf, out_json);
}

int readSnapshotPlaylists(CMediaLibrary *lib, const char *cursor, size_t limit, char **out_json) {
    VecPlaylistBriefs briefs = lib->getAllPlaylistBriefs();
    std::sort(briefs.begin(), briefs.end(), [](const PlaylistBrief &a, const PlaylistBrief &b) {
        return a.id < b.id;
    });

    const int afterId = parseNumericCursor(cursor, -1);
    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("items");
    w.StartArray();

    size_t written = 0;
    int lastId = afterId;
    for (const auto &brief : briefs) {
        if (brief.id < 0 || brief.id <= afterId) {
            continue;
        }
        writePlaylistEntity(w, brief);
        lastId = brief.id;
        ++written;
        if (written >= limit) {
            break;
        }
    }
    w.EndArray();

    bool done = true;
    if (written >= limit) {
        for (const auto &brief : briefs) {
            if (brief.id > lastId) {
                done = false;
                break;
            }
        }
    }
    w.Key("next_cursor");
    if (done || written == 0) {
        w.Null();
    } else {
        std::string next = std::string("music_playlists:") + std::to_string(lastId);
        w.String(next.c_str(), (rapidjson::SizeType)next.size());
    }
    w.Key("done");
    w.Bool(done);
    w.EndObject();
    return allocSnapshotJson(w, buf, out_json);
}

struct PlaylistMembership {
    int playlistId = -1;
    int trackId = -1;
    int position = 0;
    int64_t updatedAtMs = 0;
};

int readSnapshotPlaylistTracks(CMediaLibrary *lib, const char *cursor, size_t limit, char **out_json) {
    VecPlaylistBriefs briefs = lib->getAllPlaylistBriefs();
    std::sort(briefs.begin(), briefs.end(), [](const PlaylistBrief &a, const PlaylistBrief &b) {
        return a.id < b.id;
    });

    std::vector<PlaylistMembership> rows;
    rows.reserve(512);
    for (const auto &brief : briefs) {
        if (brief.id < 0) {
            continue;
        }
        PlaylistPtr playlist = lib->getPlaylist(brief.id);
        if (!playlist) {
            continue;
        }
        const int64_t updatedAt = playlistUpdatedAtMs(brief);
        VecMediaPtrs medias = playlist->getAll();
        for (size_t i = 0; i < medias.size(); ++i) {
            const MediaPtr &m = medias[i];
            if (!m || m->ID < 0) {
                continue;
            }
            PlaylistMembership row;
            row.playlistId = brief.id;
            row.trackId = m->ID;
            row.position = (int)i;
            row.updatedAtMs = updatedAt;
            rows.push_back(row);
        }
    }
    std::sort(rows.begin(), rows.end(), [](const PlaylistMembership &a, const PlaylistMembership &b) {
        if (a.playlistId != b.playlistId) {
            return a.playlistId < b.playlistId;
        }
        return a.trackId < b.trackId;
    });

    int afterPlaylistId = -1;
    int afterTrackId = -1;
    parsePlaylistTrackCursor(cursor, afterPlaylistId, afterTrackId);

    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("items");
    w.StartArray();

    size_t written = 0;
    int lastPlaylistId = afterPlaylistId;
    int lastTrackId = afterTrackId;
    for (const auto &row : rows) {
        const bool afterCursor =
            (row.playlistId > afterPlaylistId) ||
            (row.playlistId == afterPlaylistId && row.trackId > afterTrackId);
        if (!afterCursor) {
            continue;
        }
        writePlaylistTrackEntity(w, row.playlistId, row.trackId, row.position, row.updatedAtMs);
        lastPlaylistId = row.playlistId;
        lastTrackId = row.trackId;
        ++written;
        if (written >= limit) {
            break;
        }
    }
    w.EndArray();

    bool done = true;
    if (written >= limit) {
        for (const auto &row : rows) {
            const bool afterLast =
                (row.playlistId > lastPlaylistId) ||
                (row.playlistId == lastPlaylistId && row.trackId > lastTrackId);
            if (afterLast) {
                done = false;
                break;
            }
        }
    }
    w.Key("next_cursor");
    if (done || written == 0) {
        w.Null();
    } else {
        std::string next = std::string("music_playlist_tracks:") + std::to_string(lastPlaylistId) +
            ":" + std::to_string(lastTrackId);
        w.String(next.c_str(), (rapidjson::SizeType)next.size());
    }
    w.Key("done");
    w.Bool(done);
    w.EndObject();
    return allocSnapshotJson(w, buf, out_json);
}

int readSnapshotRatings(CMediaLibrary *lib, const char *cursor, size_t limit, char **out_json) {
    std::vector<MediaPtr> sorted = sortedLibraryMedias(lib);
    const int afterId = parseNumericCursor(cursor, -1);

    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("items");
    w.StartArray();

    size_t written = 0;
    int lastId = afterId;
    for (const auto &m : sorted) {
        if (m->ID <= afterId || normalizedRating(m) <= 0) {
            continue;
        }
        writeRatingEntity(w, m);
        lastId = m->ID;
        ++written;
        if (written >= limit) {
            break;
        }
    }
    w.EndArray();

    bool done = true;
    if (written >= limit) {
        for (const auto &m : sorted) {
            if (m->ID > lastId && normalizedRating(m) > 0) {
                done = false;
                break;
            }
        }
    }
    w.Key("next_cursor");
    if (done || written == 0) {
        w.Null();
    } else {
        std::string next = std::string("music_ratings:") + std::to_string(lastId);
        w.String(next.c_str(), (rapidjson::SizeType)next.size());
    }
    w.Key("done");
    w.Bool(done);
    w.EndObject();
    return allocSnapshotJson(w, buf, out_json);
}

int readSnapshotFavorites(CMediaLibrary *lib, const char *cursor, size_t limit, char **out_json) {
    std::vector<MediaPtr> sorted = sortedLibraryMedias(lib);
    const int afterId = parseNumericCursor(cursor, -1);

    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("items");
    w.StartArray();

    size_t written = 0;
    int lastId = afterId;
    for (const auto &m : sorted) {
        if (m->ID <= afterId || !mediaExportsAsFavorite(m)) {
            continue;
        }
        writeFavoriteEntity(w, m);
        lastId = m->ID;
        ++written;
        if (written >= limit) {
            break;
        }
    }
    w.EndArray();

    bool done = true;
    if (written >= limit) {
        for (const auto &m : sorted) {
            if (m->ID > lastId && mediaExportsAsFavorite(m)) {
                done = false;
                break;
            }
        }
    }
    w.Key("next_cursor");
    if (done || written == 0) {
        w.Null();
    } else {
        std::string next = std::string("music_favorites:") + std::to_string(lastId);
        w.String(next.c_str(), (rapidjson::SizeType)next.size());
    }
    w.Key("done");
    w.Bool(done);
    w.EndObject();
    return allocSnapshotJson(w, buf, out_json);
}

void writePlayHistoryEntity(RapidjsonWriter &w, const PlayHistoryRawRow &row) {
    w.StartObject();
    w.Key("collection");
    w.String("music_play_history");
    w.Key("entity_id");
    std::string eid = std::to_string(row.songId) + ":" + std::to_string(row.playedAtMs);
    w.String(eid.c_str(), (rapidjson::SizeType)eid.size());

    w.Key("payload");
    w.StartObject();
    writeEscaped(w, "track_id", std::to_string(row.songId));
    w.Key("played_at");
    w.Int64(row.playedAtMs);
    w.Key("deleted");
    w.Bool(false);
    w.EndObject();

    w.Key("updated_at");
    w.Int64(row.playedAtMs);
    w.EndObject();
}

int readSnapshotPlayHistory(CMediaLibrary *lib, const char *cursor, size_t limit, char **out_json) {
    const int64_t afterRowId = parseInt64Cursor(cursor, -1);
    VecPlayHistoryRaw rows = lib->listPlayHistoryRaw(afterRowId, limit, 30);

    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("items");
    w.StartArray();
    int64_t lastRowId = afterRowId;
    for (const auto &row : rows) {
        writePlayHistoryEntity(w, row);
        lastRowId = row.rowId;
    }
    w.EndArray();

    const bool done = rows.size() < limit;
    w.Key("next_cursor");
    if (done || rows.empty()) {
        w.Null();
    } else {
        std::string next = std::string("music_play_history:") + std::to_string(lastRowId);
        w.String(next.c_str(), (rapidjson::SizeType)next.size());
    }
    w.Key("done");
    w.Bool(done);
    w.EndObject();
    return allocSnapshotJson(w, buf, out_json);
}

/** 与 LocalServer findSongLyricsSource 对齐的最小实现。 */
bool findMediaLyricsSource(Media *media, std::string &sourcePath, std::string &sourceType) {
    sourceType.clear();
    sourcePath.clear();
    if (!media) {
        return false;
    }
    if (!media->lyricsFile.empty()) {
        if (MediaTags::isEmbeddedLyricsUrl(media->lyricsFile.c_str())) {
            sourcePath = media->lyricsFile;
            sourceType = "embedded";
            return true;
        }
        if (isFileExist(media->lyricsFile.c_str())) {
            sourcePath = media->lyricsFile;
            sourceType = "lrc";
            return true;
        }
    }
    if (media->url.empty()) {
        return false;
    }
    CLyricsSearchParameter searchParam(media->url.c_str(), media->artist.c_str(), media->title.c_str(), false);
    ListLyrSearchResults vLyrics;
    std::string dir = fileGetPath(media->url.c_str());
    searchMatchLyricsInDir(dir.c_str(), searchParam, vLyrics, false);
    auto it = vLyrics.getTheBestMatchLyrics();
    if (it != vLyrics.end() && it->nMatchValue >= MATCH_VALUE_OK) {
        sourcePath = it->strUrl;
        sourceType = "lrc";
        return true;
    }
    VecStrings embedded = MediaTags::getEmbeddedLyrics(media->url.c_str());
    if (!embedded.empty()) {
        sourcePath = embedded[0];
        sourceType = "embedded";
        return true;
    }
    return false;
}

bool loadMediaLyricsText(Media *media, const std::string &sourcePath, std::string &contentOut) {
    CurrentLyrics lyr;
    int ret = lyr.openLyrics(media->url.c_str(), media->duration * 1000, sourcePath.c_str());
    if (ret != ERR_OK) {
        return false;
    }
    contentOut = lyr.toString(false);
    return !contentOut.empty();
}

void writeLyricsEntity(RapidjsonWriter &w, const MediaPtr &m, const std::string &content,
                       const std::string &sourceType) {
    w.StartObject();
    w.Key("collection");
    w.String("music_lyrics");
    w.Key("entity_id");
    std::string eid = std::to_string(m->ID);
    w.String(eid.c_str(), (rapidjson::SizeType)eid.size());

    w.Key("payload");
    w.StartObject();
    writeEscaped(w, "track_id", eid);
    // 内容可能含控制字符，仍走 sanitizeUtf8
    writeEscaped(w, "content", content);
    writeEscaped(w, "source", sourceType.empty() ? "lrc" : sourceType);
    w.Key("offset_ms");
    w.Int(0);
    w.Key("deleted");
    w.Bool(false);
    w.EndObject();

    w.Key("updated_at");
    w.Int64(mediaUpdatedAtMs(m));
    w.EndObject();
}

constexpr size_t kMaxLyricsContentBytes = 256ull * 1024ull;

int readSnapshotLyrics(CMediaLibrary *lib, const char *cursor, size_t limit, char **out_json) {
    // 歌词加载较慢，缩小单页量，避免同步卡顿与包体过大。
    if (limit > 50) {
        limit = 50;
    }
    if (limit == 0) {
        limit = 30;
    }
    std::vector<MediaPtr> sorted = sortedLibraryMedias(lib);
    const int afterId = parseNumericCursor(cursor, -1);

    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("items");
    w.StartArray();

    size_t written = 0;
    int lastId = afterId;
    size_t scanIndex = 0;
    for (; scanIndex < sorted.size(); ++scanIndex) {
        const MediaPtr &m = sorted[scanIndex];
        if (m->ID <= afterId) {
            continue;
        }
        std::string sourcePath, sourceType, content;
        if (!findMediaLyricsSource(m.get(), sourcePath, sourceType)) {
            continue;
        }
        if (!loadMediaLyricsText(m.get(), sourcePath, content)) {
            continue;
        }
        if (content.size() > kMaxLyricsContentBytes) {
            ERR_LOG2("LanSync skip oversized lyrics id=%d size=%zu", m->ID, content.size());
            continue;
        }
        writeLyricsEntity(w, m, content, sourceType);
        lastId = m->ID;
        ++written;
        if (written >= limit) {
            break;
        }
    }
    w.EndArray();

    bool done = true;
    if (written >= limit) {
        for (size_t i = scanIndex + 1; i < sorted.size(); ++i) {
            // 粗略：还有更多曲目可能有歌词
            done = false;
            break;
        }
    }
    w.Key("next_cursor");
    if (done || written == 0) {
        w.Null();
    } else {
        std::string next = std::string("music_lyrics:") + std::to_string(lastId);
        w.String(next.c_str(), (rapidjson::SizeType)next.size());
    }
    w.Key("done");
    w.Bool(done);
    w.EndObject();
    return allocSnapshotJson(w, buf, out_json);
}

int cbCollections(void * /*userdata*/, char **out_json) {
    static const char *kJson =
        "["
        "{\"name\":\"music_tracks\",\"schema_version\":1},"
        "{\"name\":\"music_playlists\",\"schema_version\":1},"
        "{\"name\":\"music_playlist_tracks\",\"schema_version\":1},"
        "{\"name\":\"music_favorites\",\"schema_version\":1},"
        "{\"name\":\"music_ratings\",\"schema_version\":1},"
        "{\"name\":\"music_play_history\",\"schema_version\":1},"
        "{\"name\":\"music_lyrics\",\"schema_version\":1}"
        "]";
    *out_json = lansync_alloc_string(kJson);
    return *out_json ? 0 : -1;
}

int cbReadSnapshot(void *userdata, const char *collection, const char *cursor, size_t limit,
                   char **out_json) {
    if (!out_json) {
        return -1;
    }
    *out_json = nullptr;
    try {
        auto *lib = static_cast<CMediaLibrary *>(userdata);
        if (!lib || !collection) {
            return writeEmptySnapshot(out_json);
        }
        limit = clampSnapshotLimit(limit);
        if (std::strcmp(collection, "music_tracks") == 0) {
            return readSnapshotTracks(lib, cursor, limit, out_json);
        }
        if (std::strcmp(collection, "music_playlists") == 0) {
            return readSnapshotPlaylists(lib, cursor, limit, out_json);
        }
        if (std::strcmp(collection, "music_playlist_tracks") == 0) {
            return readSnapshotPlaylistTracks(lib, cursor, limit, out_json);
        }
        if (std::strcmp(collection, "music_ratings") == 0) {
            return readSnapshotRatings(lib, cursor, limit, out_json);
        }
        if (std::strcmp(collection, "music_favorites") == 0) {
            return readSnapshotFavorites(lib, cursor, limit, out_json);
        }
        if (std::strcmp(collection, "music_play_history") == 0) {
            return readSnapshotPlayHistory(lib, cursor, limit, out_json);
        }
        if (std::strcmp(collection, "music_lyrics") == 0) {
            return readSnapshotLyrics(lib, cursor, limit, out_json);
        }
        return writeEmptySnapshot(out_json);
    } catch (const std::exception &e) {
        ERR_LOG1("LanSync read_snapshot exception: %s", e.what());
        return writeEmptySnapshot(out_json);
    } catch (...) {
        ERR_LOG0("LanSync read_snapshot unknown exception");
        return writeEmptySnapshot(out_json);
    }
}

int cbApplySnapshot(void * /*userdata*/, const char * /*items_json*/, const char * /*context_json*/,
                    char **out_json) {
    // 桌面作为主库服务器时，快照 apply 通常不需要；占位成功。
    *out_json = lansync_alloc_string("{\"status\":\"applied\"}");
    return *out_json ? 0 : -1;
}

void writeAppliedResult(RapidjsonWriter &w, const char *operationId) {
    w.StartObject();
    w.Key("status");
    w.String("applied");
    w.Key("operation_id");
    w.String(operationId);
    w.EndObject();
}

void writeRejectedResult(RapidjsonWriter &w, const char *operationId, const char *code,
                         const char *message) {
    w.StartObject();
    w.Key("status");
    w.String("rejected");
    w.Key("operation_id");
    w.String(operationId);
    w.Key("code");
    w.String(code ? code : "rejected");
    w.Key("message");
    w.String(message ? message : "");
    w.EndObject();
}

/** Merged：用于手机新建歌单后回传桌面分配的 id。 */
void writeMergedResult(RapidjsonWriter &w, const char *operationId, const std::string &clientId,
                       int assignedId, const std::string &name) {
    w.StartObject();
    w.Key("status");
    w.String("merged");
    w.Key("operation_id");
    w.String(operationId);
    w.Key("payload");
    w.StartObject();
    writeEscaped(w, "client_id", clientId);
    writeEscaped(w, "assigned_id", std::to_string(assignedId));
    writeEscaped(w, "name", name);
    w.Key("deleted");
    w.Bool(false);
    w.EndObject();
    w.EndObject();
}

/** 手机→电脑：评分 0–5 → 桌面 0–500。 */
bool applyIncomingRating(CMediaLibrary *lib, const rapidjson::Value &ch, const char *operationId,
                         RapidjsonWriter &w) {
    if (!lib || !operationId) {
        return false;
    }
    auto eidIt = ch.FindMember("entity_id");
    if (eidIt == ch.MemberEnd() || !eidIt->value.IsString()) {
        writeRejectedResult(w, operationId, "bad_entity", "missing entity_id");
        return false;
    }
    int mediaId = 0;
    try {
        mediaId = std::stoi(eidIt->value.GetString());
    } catch (...) {
        writeRejectedResult(w, operationId, "bad_entity", "entity_id not numeric");
        return false;
    }
    MediaPtr media = lib->getMediaByID(mediaId);
    if (!media) {
        writeRejectedResult(w, operationId, "not_found", "media not found");
        return false;
    }
    auto opIt = ch.FindMember("op");
    const bool isDelete =
        opIt != ch.MemberEnd() && opIt->value.IsString() && std::strcmp(opIt->value.GetString(), "delete") == 0;
    int stars = 0;
    if (!isDelete) {
        auto payloadIt = ch.FindMember("payload");
        if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
            auto delIt = payloadIt->value.FindMember("deleted");
            if (delIt != payloadIt->value.MemberEnd() && delIt->value.IsBool() && delIt->value.GetBool()) {
                stars = 0;
            } else {
                auto ratingIt = payloadIt->value.FindMember("rating");
                if (ratingIt != payloadIt->value.MemberEnd() && ratingIt->value.IsNumber()) {
                    stars = ratingIt->value.GetInt();
                }
            }
        }
    }
    if (stars < 0) {
        stars = 0;
    }
    if (stars > 5) {
        stars = 5;
    }
    uint32_t desktopRating = (uint32_t)(stars * 100);
    if (lib->rate(media.get(), desktopRating) != ERR_OK) {
        writeRejectedResult(w, operationId, "db_error", "rate failed");
        return false;
    }
    writeAppliedResult(w, operationId);
    return true;
}

/**
 * 手机→电脑：收藏映射到评分阈值。
 * favorite=true → 至少 4 星（400）；favorite=false 且当前 ≥4 星 → 降到 3 星（300）。
 */
bool applyIncomingFavorite(CMediaLibrary *lib, const rapidjson::Value &ch, const char *operationId,
                           RapidjsonWriter &w) {
    if (!lib || !operationId) {
        return false;
    }
    auto eidIt = ch.FindMember("entity_id");
    if (eidIt == ch.MemberEnd() || !eidIt->value.IsString()) {
        writeRejectedResult(w, operationId, "bad_entity", "missing entity_id");
        return false;
    }
    int mediaId = 0;
    try {
        mediaId = std::stoi(eidIt->value.GetString());
    } catch (...) {
        writeRejectedResult(w, operationId, "bad_entity", "entity_id not numeric");
        return false;
    }
    MediaPtr media = lib->getMediaByID(mediaId);
    if (!media) {
        writeRejectedResult(w, operationId, "not_found", "media not found");
        return false;
    }
    auto opIt = ch.FindMember("op");
    bool favorite = true;
    if (opIt != ch.MemberEnd() && opIt->value.IsString() &&
        std::strcmp(opIt->value.GetString(), "delete") == 0) {
        favorite = false;
    } else {
        auto payloadIt = ch.FindMember("payload");
        if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
            auto delIt = payloadIt->value.FindMember("deleted");
            if (delIt != payloadIt->value.MemberEnd() && delIt->value.IsBool() && delIt->value.GetBool()) {
                favorite = false;
            } else {
                auto favIt = payloadIt->value.FindMember("favorite");
                if (favIt != payloadIt->value.MemberEnd() && favIt->value.IsBool()) {
                    favorite = favIt->value.GetBool();
                }
            }
        }
    }
    uint32_t next = media->rating;
    if (favorite) {
        if (next < 400) {
            next = 400;
        }
    } else if (next >= 400) {
        next = 300;
    }
    if (next != media->rating) {
        if (lib->rate(media.get(), next) != ERR_OK) {
            writeRejectedResult(w, operationId, "db_error", "rate failed");
            return false;
        }
    }
    writeAppliedResult(w, operationId);
    return true;
}

bool changeIsDelete(const rapidjson::Value &ch) {
    auto opIt = ch.FindMember("op");
    if (opIt != ch.MemberEnd() && opIt->value.IsString() &&
        std::strcmp(opIt->value.GetString(), "delete") == 0) {
        return true;
    }
    auto payloadIt = ch.FindMember("payload");
    if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
        auto delIt = payloadIt->value.FindMember("deleted");
        if (delIt != payloadIt->value.MemberEnd() && delIt->value.IsBool() && delIt->value.GetBool()) {
            return true;
        }
    }
    return false;
}

bool parseIntField(const rapidjson::Value &obj, const char *key, int *out) {
    if (!out || !obj.IsObject()) {
        return false;
    }
    auto it = obj.FindMember(key);
    if (it == obj.MemberEnd()) {
        return false;
    }
    if (it->value.IsInt() || it->value.IsUint()) {
        *out = it->value.GetInt();
        return true;
    }
    if (it->value.IsString()) {
        try {
            *out = std::stoi(it->value.GetString());
            return true;
        } catch (...) {
            return false;
        }
    }
    return false;
}

bool applyIncomingPlaylist(CMediaLibrary *lib, const rapidjson::Value &ch, const char *operationId,
                           RapidjsonWriter &w) {
    if (!lib || !operationId) {
        return false;
    }
    auto eidIt = ch.FindMember("entity_id");
    if (eidIt == ch.MemberEnd() || !eidIt->value.IsString()) {
        writeRejectedResult(w, operationId, "bad_entity", "missing entity_id");
        return false;
    }
    const std::string entityId = eidIt->value.GetString();
    int playlistId = -1;
    bool numericId = false;
    try {
        playlistId = std::stoi(entityId);
        numericId = playlistId > 0;
    } catch (...) {
        numericId = false;
    }

    std::string name;
    auto payloadIt = ch.FindMember("payload");
    if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
        auto nameIt = payloadIt->value.FindMember("name");
        if (nameIt != payloadIt->value.MemberEnd() && nameIt->value.IsString()) {
            name = sanitizeUtf8(nameIt->value.GetString());
        }
    }

    if (changeIsDelete(ch)) {
        if (!numericId) {
            writeAppliedResult(w, operationId); // 本地临时 id，桌面无对应项
            return true;
        }
        PlaylistPtr existing = lib->getPlaylist(playlistId);
        if (!existing) {
            writeAppliedResult(w, operationId);
            return true;
        }
        lib->deltePlaylist(playlistId);
        writeAppliedResult(w, operationId);
        return true;
    }

    PlaylistPtr pl = numericId ? lib->getPlaylist(playlistId) : nullptr;
    if (!pl) {
        // 手机新建歌单：在桌面创建并 Merged 回传 assigned_id，供手机 id 融合。
        if (name.empty()) {
            name = "Playlist";
        }
        pl = lib->newPlaylist(name.c_str());
        if (!pl || pl->id <= 0) {
            writeRejectedResult(w, operationId, "db_error", "newPlaylist failed");
            return false;
        }
        writeMergedResult(w, operationId, entityId, pl->id, name);
        return true;
    }
    if (name.empty()) {
        writeRejectedResult(w, operationId, "bad_payload", "empty name");
        return false;
    }
    pl->name = name;
    pl->refreshTimeModified();
    if (lib->savePlaylist(pl) != ERR_OK) {
        writeRejectedResult(w, operationId, "db_error", "savePlaylist failed");
        return false;
    }
    writeAppliedResult(w, operationId);
    return true;
}

bool applyIncomingPlaylistTrack(CMediaLibrary *lib, const rapidjson::Value &ch,
                                const char *operationId, RapidjsonWriter &w) {
    if (!lib || !operationId) {
        return false;
    }
    int playlistId = 0;
    int trackId = 0;
    auto payloadIt = ch.FindMember("payload");
    if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
        parseIntField(payloadIt->value, "playlist_id", &playlistId);
        parseIntField(payloadIt->value, "track_id", &trackId);
    }
    if ((playlistId <= 0 || trackId <= 0)) {
        auto eidIt = ch.FindMember("entity_id");
        if (eidIt != ch.MemberEnd() && eidIt->value.IsString()) {
            std::string eid = eidIt->value.GetString();
            auto colon = eid.find(':');
            if (colon != std::string::npos) {
                try {
                    if (playlistId <= 0) {
                        playlistId = std::stoi(eid.substr(0, colon));
                    }
                    if (trackId <= 0) {
                        trackId = std::stoi(eid.substr(colon + 1));
                    }
                } catch (...) {
                }
            }
        }
    }
    if (playlistId <= 0 || trackId <= 0) {
        writeRejectedResult(w, operationId, "bad_entity", "playlist_id/track_id required");
        return false;
    }
    PlaylistPtr pl = lib->getPlaylist(playlistId);
    if (!pl) {
        writeRejectedResult(w, operationId, "not_found", "playlist not found");
        return false;
    }
    if (changeIsDelete(ch)) {
        MediaPtr media = pl->getItemByID(trackId);
        if (media) {
            VecMediaPtrs one{media};
            pl->removeItems(one);
            pl->refreshTimeModified();
            if (lib->savePlaylist(pl) != ERR_OK) {
                writeRejectedResult(w, operationId, "db_error", "savePlaylist failed");
                return false;
            }
        }
        writeAppliedResult(w, operationId);
        return true;
    }
    MediaPtr media = lib->getMediaByID(trackId);
    if (!media) {
        writeRejectedResult(w, operationId, "not_found", "media not found");
        return false;
    }
    int position = -1;
    if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
        parseIntField(payloadIt->value, "position", &position);
    }
    int existingIndex = -1;
    pl->getItemByID(trackId, &existingIndex);
    if (existingIndex < 0) {
        int insertAt = position >= 0 ? position : (int)pl->getCount();
        if (insertAt > (int)pl->getCount()) {
            insertAt = (int)pl->getCount();
        }
        pl->insertItem(insertAt, media);
    } else if (position >= 0 && position != existingIndex) {
        int to = position;
        if (to >= (int)pl->getCount()) {
            to = (int)pl->getCount() - 1;
        }
        if (to < 0) {
            to = 0;
        }
        pl->moveItem(existingIndex, to);
    }
    pl->refreshTimeModified();
    if (lib->savePlaylist(pl) != ERR_OK) {
        writeRejectedResult(w, operationId, "db_error", "savePlaylist failed");
        return false;
    }
    writeAppliedResult(w, operationId);
    return true;
}

std::string isoUtcFromEpochMs(int64_t ms) {
    if (ms <= 0) {
        return {};
    }
    time_t t = (time_t)(ms / 1000);
    char buf[40];
    std::strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", std::gmtime(&t));
    return buf;
}

bool applyIncomingPlayHistory(CMediaLibrary *lib, const rapidjson::Value &ch,
                              const char *operationId, RapidjsonWriter &w) {
    if (!lib || !operationId) {
        return false;
    }
    if (changeIsDelete(ch)) {
        writeAppliedResult(w, operationId); // 桌面暂不删单条历史
        return true;
    }
    int trackId = 0;
    int64_t playedAtMs = 0;
    auto payloadIt = ch.FindMember("payload");
    if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
        parseIntField(payloadIt->value, "track_id", &trackId);
        auto atIt = payloadIt->value.FindMember("played_at");
        if (atIt != payloadIt->value.MemberEnd() && atIt->value.IsNumber()) {
            playedAtMs = atIt->value.GetInt64();
        }
    }
    if (trackId <= 0 || playedAtMs <= 0) {
        auto eidIt = ch.FindMember("entity_id");
        if (eidIt != ch.MemberEnd() && eidIt->value.IsString()) {
            std::string eid = eidIt->value.GetString();
            auto colon = eid.find(':');
            if (colon != std::string::npos) {
                try {
                    if (trackId <= 0) {
                        trackId = std::stoi(eid.substr(0, colon));
                    }
                    if (playedAtMs <= 0) {
                        playedAtMs = std::stoll(eid.substr(colon + 1));
                    }
                } catch (...) {
                }
            }
        }
    }
    if (trackId <= 0 || playedAtMs <= 0) {
        writeRejectedResult(w, operationId, "bad_payload", "track_id/played_at required");
        return false;
    }
    std::string iso = isoUtcFromEpochMs(playedAtMs);
    if (iso.empty()) {
        writeRejectedResult(w, operationId, "bad_payload", "invalid played_at");
        return false;
    }
    ResultCode rc = lib->addPlayHistory(trackId, iso.c_str());
    if (rc != ERR_OK && rc != ERR_NOT_FOUND) {
        writeRejectedResult(w, operationId, "db_error", "addPlayHistory failed");
        return false;
    }
    if (rc == ERR_NOT_FOUND) {
        writeRejectedResult(w, operationId, "not_found", "media not found");
        return false;
    }
    writeAppliedResult(w, operationId);
    return true;
}

bool writeUtf8File(const std::string &path, const std::string &content) {
    FILE *fp = std::fopen(path.c_str(), "wb");
    if (!fp) {
        return false;
    }
    size_t n = content.size();
    size_t got = n > 0 ? std::fwrite(content.data(), 1, n, fp) : 0;
    std::fclose(fp);
    return got == n;
}

bool applyIncomingLyrics(CMediaLibrary *lib, const rapidjson::Value &ch, const char *operationId,
                         RapidjsonWriter &w) {
    if (!lib || !operationId) {
        return false;
    }
    auto eidIt = ch.FindMember("entity_id");
    if (eidIt == ch.MemberEnd() || !eidIt->value.IsString()) {
        writeRejectedResult(w, operationId, "bad_entity", "missing entity_id");
        return false;
    }
    int mediaId = 0;
    try {
        mediaId = std::stoi(eidIt->value.GetString());
    } catch (...) {
        writeRejectedResult(w, operationId, "bad_entity", "entity_id not numeric");
        return false;
    }
    MediaPtr media = lib->getMediaByID(mediaId);
    if (!media) {
        writeRejectedResult(w, operationId, "not_found", "media not found");
        return false;
    }
    if (changeIsDelete(ch)) {
        media->lyricsFile.clear();
        lib->updateMediaInfo(media.get());
        writeAppliedResult(w, operationId);
        return true;
    }
    std::string content;
    int offsetMs = 0;
    auto payloadIt = ch.FindMember("payload");
    if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
        auto cIt = payloadIt->value.FindMember("content");
        if (cIt != payloadIt->value.MemberEnd() && cIt->value.IsString()) {
            content = cIt->value.GetString();
        }
        parseIntField(payloadIt->value, "offset_ms", &offsetMs);
    }
    if (content.empty()) {
        writeRejectedResult(w, operationId, "bad_payload", "empty lyrics content");
        return false;
    }
    // 将 offset 写入 LRC 头（若尚未有），便于桌面端打开时生效。
    if (offsetMs != 0 && content.find("[offset:") == std::string::npos &&
        content.find("[offset：") == std::string::npos) {
        content = std::string("[offset:") + std::to_string(offsetMs) + "]\n" + content;
    }
    if (content.size() > kMaxLyricsContentBytes) {
        writeRejectedResult(w, operationId, "too_large", "lyrics exceeds 256KiB");
        return false;
    }
    if (media->url.empty()) {
        writeRejectedResult(w, operationId, "no_path", "media url empty");
        return false;
    }
    std::string dir = fileGetPath(media->url.c_str());
    std::string title = fileGetTitle(media->url.c_str());
    if (title.empty()) {
        title = std::to_string(media->ID);
    }
    title = fileNameFilterInvalidChars(title.c_str());
    std::string path = dir + title + ".lrc";
    if (!writeUtf8File(path, content)) {
        writeRejectedResult(w, operationId, "io_error", "write lrc failed");
        return false;
    }
    media->lyricsFile = path;
    if (lib->updateMediaInfo(media.get()) != ERR_OK) {
        writeRejectedResult(w, operationId, "db_error", "updateMediaInfo failed");
        return false;
    }
    writeAppliedResult(w, operationId);
    return true;
}

constexpr size_t kMaxCoverContentBytes = 512ull * 1024ull;

std::string normalizeCoverExt(const std::string &ext) {
    if (ext == ".png" || ext == ".gif" || ext == ".bmp" || ext == ".jpg" || ext == ".jpeg") {
        return ext == ".jpeg" ? ".jpg" : ext;
    }
    return ".jpg";
}

/**
 * 手机在线下载封面 → 旁路图写到歌曲同目录（已有外置封面则不覆盖）。
 * 不写内嵌图；成功后下次快照会带 cover_file_id。
 */
bool applyIncomingCover(CMediaLibrary *lib, const rapidjson::Value &ch, const char *operationId,
                        RapidjsonWriter &w) {
    if (!lib || !operationId) {
        return false;
    }
    auto eidIt = ch.FindMember("entity_id");
    if (eidIt == ch.MemberEnd() || !eidIt->value.IsString()) {
        writeRejectedResult(w, operationId, "bad_entity", "missing entity_id");
        return false;
    }
    int mediaId = 0;
    try {
        mediaId = std::stoi(eidIt->value.GetString());
    } catch (...) {
        writeRejectedResult(w, operationId, "bad_entity", "entity_id not numeric");
        return false;
    }
    MediaPtr media = lib->getMediaByID(mediaId);
    if (!media) {
        writeRejectedResult(w, operationId, "not_found", "media not found");
        return false;
    }
    if (changeIsDelete(ch)) {
        // 删除外置封面风险高，暂不支持手机侧删除桌面封面。
        writeAppliedResult(w, operationId);
        return true;
    }
    if (!resolveExternalAlbumArtPath(media).empty()) {
        writeAppliedResult(w, operationId);
        return true;
    }
    std::string contentB64;
    std::string ext = ".jpg";
    auto payloadIt = ch.FindMember("payload");
    if (payloadIt != ch.MemberEnd() && payloadIt->value.IsObject()) {
        auto bIt = payloadIt->value.FindMember("content_b64");
        if (bIt != payloadIt->value.MemberEnd() && bIt->value.IsString()) {
            contentB64 = bIt->value.GetString();
        }
        auto eIt = payloadIt->value.FindMember("ext");
        if (eIt != payloadIt->value.MemberEnd() && eIt->value.IsString()) {
            ext = normalizeCoverExt(eIt->value.GetString());
        }
    }
    if (contentB64.empty()) {
        writeRejectedResult(w, operationId, "bad_payload", "empty cover content");
        return false;
    }
    std::string imageData;
    if (!base64Decode(contentB64.c_str(), contentB64.size(), imageData) || imageData.empty()) {
        writeRejectedResult(w, operationId, "bad_payload", "invalid base64 cover");
        return false;
    }
    if (imageData.size() > kMaxCoverContentBytes) {
        writeRejectedResult(w, operationId, "too_large", "cover exceeds 512KiB");
        return false;
    }
    if (media->url.empty() || !isFileExist(media->url.c_str())) {
        writeRejectedResult(w, operationId, "no_path", "media file missing");
        return false;
    }
    std::string dir = fileGetPath(media->url.c_str());
    if (dir.empty() || !isDirExist(dir.c_str())) {
        writeRejectedResult(w, operationId, "no_path", "media directory missing");
        return false;
    }
    std::string title = fileGetTitle(media->url.c_str());
    if (title.empty()) {
        title = std::to_string(media->ID);
    }
    title = fileNameFilterInvalidChars(title.c_str());
    std::string path = dir + title + ext;
    if (!writeFile(path.c_str(), imageData.data(), imageData.size())) {
        writeRejectedResult(w, operationId, "io_error", "write cover failed");
        return false;
    }
    writeAppliedResult(w, operationId);
    return true;
}

int cbApplyChanges(void *userdata, const char *changes_json, const char * /*context_json*/,
                   char **out_json) {
    auto *lib = static_cast<CMediaLibrary *>(userdata);
    rapidjson::Document doc;
    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    w.Key("results");
    w.StartArray();
    if (changes_json && doc.Parse(changes_json).IsArray()) {
        for (auto &ch : doc.GetArray()) {
            if (!ch.IsObject()) {
                continue;
            }
            auto it = ch.FindMember("operation_id");
            if (it == ch.MemberEnd() || !it->value.IsString()) {
                continue;
            }
            const char *opId = it->value.GetString();
            auto colIt = ch.FindMember("collection");
            const char *collection =
                (colIt != ch.MemberEnd() && colIt->value.IsString()) ? colIt->value.GetString() : "";
            if (std::strcmp(collection, "music_ratings") == 0) {
                applyIncomingRating(lib, ch, opId, w);
            } else if (std::strcmp(collection, "music_favorites") == 0) {
                applyIncomingFavorite(lib, ch, opId, w);
            } else if (std::strcmp(collection, "music_playlists") == 0) {
                applyIncomingPlaylist(lib, ch, opId, w);
            } else if (std::strcmp(collection, "music_playlist_tracks") == 0) {
                applyIncomingPlaylistTrack(lib, ch, opId, w);
            } else if (std::strcmp(collection, "music_play_history") == 0) {
                applyIncomingPlayHistory(lib, ch, opId, w);
            } else if (std::strcmp(collection, "music_lyrics") == 0) {
                applyIncomingLyrics(lib, ch, opId, w);
            } else if (std::strcmp(collection, "music_covers") == 0) {
                applyIncomingCover(lib, ch, opId, w);
            } else {
                writeRejectedResult(w, opId, "unsupported", "collection not writable");
            }
        }
    }
    w.EndArray();
    w.EndObject();
    *out_json = lansync_alloc_string(buf.GetString());
    return *out_json ? 0 : -1;
}

/** 与协议 FILE_CHUNK_SIZE 一致：1 MiB。 */
constexpr uint64_t kFileChunkSize = 1024ull * 1024ull;

struct ShaCacheEntry {
    int64_t mtime = 0;
    uint64_t size = 0;
    std::string hex;
};

std::mutex g_shaCacheMu;
std::unordered_map<std::string, ShaCacheEntry> g_shaCache;

std::string toHexLower(const unsigned char *digest, size_t len) {
    static const char *kHex = "0123456789abcdef";
    std::string out;
    out.resize(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out[i * 2] = kHex[(digest[i] >> 4) & 0xF];
        out[i * 2 + 1] = kHex[digest[i] & 0xF];
    }
    return out;
}

bool fileStatPath(const std::string &path, int64_t *mtime, uint64_t *size) {
    struct stat st {};
    if (stat(path.c_str(), &st) != 0) {
        return false;
    }
    if (mtime) {
        *mtime = (int64_t)st.st_mtime;
    }
    if (size) {
        *size = (uint64_t)st.st_size;
    }
    return true;
}

std::string sha256FileHex(const std::string &path) {
    int64_t mtime = 0;
    uint64_t size = 0;
    if (!fileStatPath(path, &mtime, &size)) {
        return {};
    }
    {
        std::lock_guard<std::mutex> lock(g_shaCacheMu);
        auto it = g_shaCache.find(path);
        if (it != g_shaCache.end() && it->second.mtime == mtime && it->second.size == size) {
            return it->second.hex;
        }
    }

    FILE *fp = std::fopen(path.c_str(), "rb");
    if (!fp) {
        return {};
    }
    mbedtls_sha256_context ctx;
    mbedtls_sha256_init(&ctx);
    if (mbedtls_sha256_starts(&ctx, 0) != 0) {
        mbedtls_sha256_free(&ctx);
        std::fclose(fp);
        return {};
    }
    unsigned char buf[64 * 1024];
    while (true) {
        size_t n = std::fread(buf, 1, sizeof(buf), fp);
        if (n == 0) {
            break;
        }
        if (mbedtls_sha256_update(&ctx, buf, n) != 0) {
            mbedtls_sha256_free(&ctx);
            std::fclose(fp);
            return {};
        }
    }
    std::fclose(fp);
    unsigned char digest[32];
    if (mbedtls_sha256_finish(&ctx, digest) != 0) {
        mbedtls_sha256_free(&ctx);
        return {};
    }
    mbedtls_sha256_free(&ctx);
    std::string hex = toHexLower(digest, sizeof(digest));
    {
        std::lock_guard<std::mutex> lock(g_shaCacheMu);
        g_shaCache[path] = ShaCacheEntry{mtime, size, hex};
    }
    return hex;
}

MediaPtr resolveMediaByFileId(CMediaLibrary *lib, const char *file_id) {
    if (!lib || !file_id || !file_id[0]) {
        return nullptr;
    }
    // media:{numericId} — 当前导出格式
    if (std::strncmp(file_id, "media:", 6) == 0) {
        try {
            int id = std::stoi(file_id + 6);
            return lib->getMediaByID(id);
        } catch (...) {
            return nullptr;
        }
    }
    // cover:{numericId} — 外置封面，仍先解析到 Media
    if (std::strncmp(file_id, "cover:", 6) == 0) {
        try {
            int id = std::stoi(file_id + 6);
            return lib->getMediaByID(id);
        } catch (...) {
            return nullptr;
        }
    }
    // 兼容旧客户端：path:/abs/path
    if (std::strncmp(file_id, "path:", 5) == 0) {
        MediaPtr byUrl = lib->getMediaByUrl(file_id + 5);
        if (byUrl) {
            return byUrl;
        }
        // 路径可能经 sanitize 后与库内不完全一致，退化为扫表
        PlaylistPtr all = lib->getAll();
        VecMediaPtrs medias = all ? all->getAll() : VecMediaPtrs{};
        const char *want = file_id + 5;
        for (const auto &m : medias) {
            if (m && !m->url.empty() && m->url == want) {
                return m;
            }
        }
        return nullptr;
    }
    // 兼容旧 musicHash
    PlaylistPtr all = lib->getAll();
    VecMediaPtrs medias = all ? all->getAll() : VecMediaPtrs{};
    for (const auto &m : medias) {
        if (m && !m->musicHash.empty() && m->musicHash == file_id) {
            return m;
        }
    }
    return nullptr;
}

/** 解析 file_id 到实际可读路径（音频或外置封面）。 */
std::string resolveTransferPath(CMediaLibrary *lib, const char *file_id) {
    if (!lib || !file_id || !file_id[0]) {
        return {};
    }
    if (std::strncmp(file_id, "cover:", 6) == 0) {
        MediaPtr media = resolveMediaByFileId(lib, file_id);
        if (!media) {
            return {};
        }
        return resolveExternalAlbumArtPath(media);
    }
    MediaPtr media = resolveMediaByFileId(lib, file_id);
    if (!media || media->url.empty()) {
        return {};
    }
    return media->url;
}

uint32_t totalChunksForSize(uint64_t size) {
    if (size == 0) {
        return 1;
    }
    return (uint32_t)((size + kFileChunkSize - 1) / kFileChunkSize);
}

int cbFileStat(void *userdata, const char *file_id, char **out_json) {
    if (!out_json) {
        return -1;
    }
    *out_json = nullptr;
    auto *lib = static_cast<CMediaLibrary *>(userdata);
    std::string path = resolveTransferPath(lib, file_id);
    if (path.empty()) {
        ERR_LOG1("LanSync file_stat not found id=%s", file_id ? file_id : "");
        return -1;
    }
    int64_t mtime = 0;
    uint64_t size = 0;
    if (!fileStatPath(path, &mtime, &size)) {
        ERR_LOG1("LanSync file_stat missing path=%s", path.c_str());
        return -1;
    }
    ERR_LOG2("LanSync file_stat begin id=%s size=%llu", file_id ? file_id : "",
             (unsigned long long)size);
    std::string sha = sha256FileHex(path);
    if (sha.empty()) {
        ERR_LOG1("LanSync file_stat sha failed path=%s", path.c_str());
        return -1;
    }
    ERR_LOG1("LanSync file_stat sha ok id=%s", file_id ? file_id : "");
    std::string id = file_id ? file_id : "";
    uint32_t total = totalChunksForSize(size);
    rapidjson::StringBuffer buf;
    RapidjsonWriter w(buf);
    w.StartObject();
    writeEscaped(w, "file_id", id);
    w.Key("size");
    w.Uint64(size);
    writeEscaped(w, "sha256", sha);
    w.Key("chunk_size");
    w.Uint64(kFileChunkSize);
    w.Key("total_chunks");
    w.Uint(total);
    w.EndObject();
    *out_json = lansync_alloc_string(buf.GetString());
    return *out_json ? 0 : -1;
}

int cbFileReadChunk(void *userdata, const char *file_id, uint32_t chunk_index, uint8_t **out_buf,
                    size_t *out_len) {
    if (!out_buf || !out_len) {
        return -1;
    }
    *out_buf = nullptr;
    *out_len = 0;
    auto *lib = static_cast<CMediaLibrary *>(userdata);
    std::string path = resolveTransferPath(lib, file_id);
    if (path.empty()) {
        return -1;
    }
    uint64_t size = 0;
    if (!fileStatPath(path, nullptr, &size)) {
        return -1;
    }
    uint32_t total = totalChunksForSize(size);
    if (chunk_index >= total) {
        return -1;
    }
    uint64_t offset = (uint64_t)chunk_index * kFileChunkSize;
    if (offset > size) {
        return -1;
    }
    size_t want = (size_t)std::min(kFileChunkSize, size - offset);
    FILE *fp = std::fopen(path.c_str(), "rb");
    if (!fp) {
        return -1;
    }
    if (std::fseek(fp, (long)offset, SEEK_SET) != 0) {
        std::fclose(fp);
        return -1;
    }
    std::vector<uint8_t> buf(want);
    size_t got = want > 0 ? std::fread(buf.data(), 1, want, fp) : 0;
    std::fclose(fp);
    if (got != want) {
        return -1;
    }
    if (want == 0) {
        uint8_t dummy = 0;
        return lansync_alloc_bytes(&dummy, 0, out_buf, out_len) == 0 ? 0 : -1;
    }
    return lansync_alloc_bytes(buf.data(), got, out_buf, out_len) == 0 ? 0 : -1;
}

} // namespace

HostNodeCallbacks musicSyncNodeCallbacks(void *userdata) {
    HostNodeCallbacks cb{};
    std::memset(&cb, 0, sizeof(cb));
    cb.userdata = userdata;
    cb.collections = cbCollections;
    cb.read_snapshot = cbReadSnapshot;
    cb.apply_snapshot = cbApplySnapshot;
    cb.apply_changes = cbApplyChanges;
    cb.file_stat = cbFileStat;
    cb.file_read_chunk = cbFileReadChunk;
    return cb;
}
