#include "MusicSyncNode.h"

#include "lan_sync.h"
#include "../Utils/Utils.h"
#include "../MPlayer/MediaLibrary.h"
#include "../MPlayer/Playlist.h"
#include "../Utils/rapidjson.h"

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
 * 桌面 ContentProvider：从 CMediaLibrary 导出 music_tracks 快照。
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
    std::string fileId = std::string("media:") + std::to_string(m->ID);
    writeEscaped(w, "file_id", fileId);
    w.EndObject();

    w.Key("updated_at");
    w.Int64(mediaUpdatedAtMs(m));
    w.EndObject();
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
        if (!lib || !collection || std::strcmp(collection, "music_tracks") != 0) {
            *out_json = lansync_alloc_string("{\"items\":[],\"next_cursor\":null,\"done\":true}");
            return *out_json ? 0 : -1;
        }
        if (limit == 0) {
            limit = 500;
        }
        if (limit > 1000) {
            limit = 1000;
        }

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

        int afterId = -1;
        if (cursor && cursor[0]) {
            // 游标格式：music_tracks\0entity_id 或纯 entity_id
            const char *idPart = cursor;
            // C 字符串遇 '\0' 即结束；协议用 collection\0id，桥接层可能传完整二进制。
            // 若 cursor 含 NUL 后半段不可见，这里兼容 "music_tracks:123" 与纯数字。
            const char *colon = std::strrchr(cursor, ':');
            if (colon && colon[1]) {
                idPart = colon + 1;
            }
            try {
                afterId = std::stoi(idPart);
            } catch (...) {
                afterId = -1;
            }
        }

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
            // 与 memory store 一致：collection + NUL + entity_id；JSON 里用可见分隔符
            std::string next = std::string("music_tracks:") + std::to_string(lastId);
            w.String(next.c_str(), (rapidjson::SizeType)next.size());
        }
        w.Key("done");
        w.Bool(done);
        w.EndObject();

        *out_json = lansync_alloc_string(buf.GetString());
        if (!*out_json) {
            ERR_LOG1("LanSync read_snapshot alloc failed size=%zu", (size_t)buf.GetSize());
            return -1;
        }
        return 0;
    } catch (const std::exception &e) {
        ERR_LOG1("LanSync read_snapshot exception: %s", e.what());
        *out_json = lansync_alloc_string("{\"items\":[],\"next_cursor\":null,\"done\":true}");
        return *out_json ? 0 : -1;
    } catch (...) {
        ERR_LOG0("LanSync read_snapshot unknown exception");
        *out_json = lansync_alloc_string("{\"items\":[],\"next_cursor\":null,\"done\":true}");
        return *out_json ? 0 : -1;
    }
}

int cbApplySnapshot(void * /*userdata*/, const char * /*items_json*/, const char * /*context_json*/,
                    char **out_json) {
    // 桌面作为主库服务器时，快照 apply 通常不需要；占位成功。
    *out_json = lansync_alloc_string("{\"status\":\"applied\"}");
    return *out_json ? 0 : -1;
}

int cbApplyChanges(void * /*userdata*/, const char *changes_json, const char * /*context_json*/,
                   char **out_json) {
    // MVP：对每条 change 回 applied，后续再写回收藏/评分/歌单。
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
            w.StartObject();
            w.Key("status");
            w.String("applied");
            w.Key("operation_id");
            w.String(it->value.GetString());
            w.EndObject();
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
    MediaPtr media = resolveMediaByFileId(lib, file_id);
    if (!media || media->url.empty()) {
        ERR_LOG1("LanSync file_stat not found id=%s", file_id ? file_id : "");
        return -1;
    }
    int64_t mtime = 0;
    uint64_t size = 0;
    if (!fileStatPath(media->url, &mtime, &size)) {
        ERR_LOG1("LanSync file_stat missing path=%s", media->url.c_str());
        return -1;
    }
    ERR_LOG2("LanSync file_stat begin id=%s size=%llu", file_id ? file_id : "",
             (unsigned long long)size);
    std::string sha = sha256FileHex(media->url);
    if (sha.empty()) {
        ERR_LOG1("LanSync file_stat sha failed path=%s", media->url.c_str());
        return -1;
    }
    ERR_LOG1("LanSync file_stat sha ok id=%s", file_id ? file_id : "");
    std::string id = file_id ? file_id : "";
    if (id.empty()) {
        id = std::string("media:") + std::to_string(media->ID);
    }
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
    MediaPtr media = resolveMediaByFileId(lib, file_id);
    if (!media || media->url.empty()) {
        return -1;
    }
    uint64_t size = 0;
    if (!fileStatPath(media->url, nullptr, &size)) {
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
    FILE *fp = std::fopen(media->url.c_str(), "rb");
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
