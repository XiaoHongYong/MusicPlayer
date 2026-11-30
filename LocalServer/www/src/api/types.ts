export type PlayerStatus = 'idle' | 'loading' | 'playing' | 'paused' | 'error';
export type RepeatMode = 'off' | 'one' | 'all';

/** LAN Sync mDNS / manual candidate (matches Rust ServerCandidate JSON). */
export interface SyncServerCandidate {
  instance_name?: string;
  addresses?: string[];
  port?: number;
  server_id?: string;
  txt?: {
    sid?: string;
    product?: string;
    fp?: string;
    tfp?: string;
  };
}

export type SyncRole = 'server' | 'client';

export interface SyncOnceSummary {
  latest_sequence?: number;
  last_applied?: number;
  pulled?: number;
  server_time?: number;
}

export interface SyncLastResult {
  at: number;
  summary: SyncOnceSummary;
}

export interface SyncPairingStatus {
  server_id?: string;
  server_name?: string;
  last_host?: string;
  last_port?: number;
}

export interface SyncStatus {
  available?: boolean;
  server_running: boolean;
  client_ready: boolean;
  /** null/undefined = not chosen yet (first-run onboarding). */
  role?: SyncRole | null;
  last_error?: string;
  syncing?: boolean;
  last_sync?: SyncLastResult | null;
}

export interface SyncDiscoverResult {
  candidates: SyncServerCandidate[];
}

export interface SyncManualResult {
  candidate: SyncServerCandidate;
}

export interface SyncPairingCreated {
  passcode: string;
  pairing_id: string;
}

export interface SyncPairingClientInfo {
  device_id: string;
  device_name: string;
  device_type: string;
}

export interface SyncServerPairingStatus {
  active: boolean;
  pairing_id?: string | null;
  state: string;
  passcode?: string | null;
  client?: SyncPairingClientInfo | null;
}

export type SyncDevicePresence = 'online' | 'idle' | 'offline' | 'revoked';

export interface SyncDeviceRecord {
  device_id: string;
  device_name?: string;
  device_type?: string;
  status?: string;
  presence?: SyncDevicePresence;
  paired_at?: number;
  last_seen_at?: number;
  last_sync_at?: number;
  library_tracks?: number;
}

export interface SyncLibraryStats {
  tracks: number;
}

export interface SyncDevicesResult {
  devices: SyncDeviceRecord[];
  library?: SyncLibraryStats;
}

export interface SyncHistoryEntry {
  device_id: string;
  device_name?: string;
  device_type?: string;
  kind: 'paired' | 'sync' | string;
  at: number;
  tracks?: number;
  last_sync_at?: number;
}

export interface SyncHistoryResult {
  entries: SyncHistoryEntry[];
}

export interface Song {
  id: number;
  artist: string;
  album: string;
  title: string;
  year: number;
  genre: string;
  url: string;
  duration: number;
  fileSize: number;
  timeAdded: number;
  timePlayed: number;
  lyricsFile: string;
  rating: number;
  format: string;
  play_count: number;
  has_lyrics: boolean;
  bitRate: number;
  channels: number;
  bitsPerSample: number;
  sampleRate: number;
}

export interface PlayerState {
  state: PlayerStatus;
  player_id: string;
  song_id: number | null;
  position: number;
  duration: number;
  volume: number;
  shuffle: boolean;
  repeat: RepeatMode;
  state_version: number;
}

export interface QueueItem {
  item_id: number;
  song: Song;
}

export interface LibrarySnapshot {
  version: number;
  generated_at: string;
  artists: string[];
  albums: string[];
  genres: string[];
  songs: Song[];
}

export interface Bootstrap {
  server: { version: string };
  settings: Record<string, unknown>;
  player: PlayerState;
  queue: { items: QueueItem[] };
  library: {
    snapshot_version: number;
    song_count: number;
    album_count: number;
    artist_count: number;
  };
}

export interface LyricsLine {
  time: number | null;
  text: string;
}

export interface SongLyrics {
  song_id: number;
  has_lyrics: boolean;
  synced?: boolean;
  source?: string;
  source_type?: 'lrc' | 'txt' | 'embedded';
  content?: string;
  lines?: LyricsLine[];
  error?: string;
}

export interface ScanStatus {
  state: 'idle' | 'running' | 'finished';
  total: number;
  scanned: number;
  snapshot_version: number;
}

export interface PlaylistBrief {
  id: number;
  name: string;
  count: number;
  duration: number;
  rating: number;
  time_modified: number;
}

export interface PlaylistDetail extends PlaylistBrief {
  songs: Song[];
}

export interface HistoryDayItem {
  song_id: number;
  count: number;
  last_played_at: string;
}

export interface HistoryRecent {
  days: { date: string; items: HistoryDayItem[] }[];
}

export interface SongFact {
  id: number;
  title: string;
  artist: string;
  album: string;
  genre: string;
  year: number;
  duration: number;
  rating: number;
  play_count: number;
}

export interface NamedAggregate {
  name: string;
  artist?: string;
  song_count: number;
  play_count: number;
}

export interface RecentPlay {
  date: string;
  song_id: number;
  count: number;
}

export interface DailyPlayCount {
  date: string;
  count: number;
}

export interface StatisticsSnapshot {
  version: number;
  generated_at: string;
  overview?: {
    song_count: number;
    album_count: number;
    artist_count: number;
    total_duration_ms: number;
    total_play_count: number;
  };
  song_facts: SongFact[];
  artist_aggregates?: NamedAggregate[];
  album_aggregates?: NamedAggregate[];
  genre_aggregates?: NamedAggregate[];
  rating_distribution?: { rating: number; count: number }[];
  daily_play_counts?: DailyPlayCount[];
  recent_plays: RecentPlay[];
}
