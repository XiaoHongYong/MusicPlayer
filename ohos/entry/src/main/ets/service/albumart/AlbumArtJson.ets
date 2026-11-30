/**
 * 轻量 JSON 取值辅助（MusicBrainz / 网易云 / iTunes 响应）。
 */
export class AlbumArtJson {
  static asObject(value: Object | null): Record<string, Object> | null {
    if (value === null) {
      return null;
    }
    if (typeof value !== 'object' || Array.isArray(value)) {
      return null;
    }
    return value as Record<string, Object>;
  }

  static asArray(value: Object | null): Object[] {
    if (value === null || !Array.isArray(value)) {
      return [];
    }
    return value as Object[];
  }

  static obj(parent: Record<string, Object>, key: string): Record<string, Object> | null {
    return AlbumArtJson.asObject(AlbumArtJson.raw(parent, key));
  }

  static arr(parent: Record<string, Object>, key: string): Object[] {
    return AlbumArtJson.asArray(AlbumArtJson.raw(parent, key));
  }

  static str(parent: Record<string, Object>, key: string): string {
    const value: Object | null = AlbumArtJson.raw(parent, key);
    if (value === null) {
      return '';
    }
    if (typeof value === 'string') {
      return value;
    }
    if (typeof value === 'number' || typeof value === 'boolean') {
      return `${value}`;
    }
    return '';
  }

  static int(parent: Record<string, Object>, key: string): number {
    const value: Object | null = AlbumArtJson.raw(parent, key);
    if (value === null) {
      return 0;
    }
    if (typeof value === 'number') {
      return Math.trunc(value);
    }
    if (typeof value === 'string') {
      const n: number = Number.parseInt(value, 10);
      return Number.isNaN(n) ? 0 : n;
    }
    return 0;
  }

  static parseObject(text: string): Record<string, Object> | null {
    try {
      return AlbumArtJson.asObject(JSON.parse(text) as Object);
    } catch (_error) {
      return null;
    }
  }

  /** 缺 key 或值为 null 时返回 null（避免 Object.prototype / Function.call）。 */
  private static raw(parent: Record<string, Object>, key: string): Object | null {
    const keys: string[] = Object.keys(parent);
    if (keys.indexOf(key) < 0) {
      return null;
    }
    const value: Object | null = parent[key] as Object | null;
    return value;
  }
}

