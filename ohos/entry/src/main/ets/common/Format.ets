export class Format {
  /**
   * 毫秒转 mm:ss，超过一小时显示 h:mm:ss。
   */
  static duration(milliseconds: number): string {
    if (!Number.isFinite(milliseconds) || milliseconds < 0) {
      return '0:00';
    }
    const totalSeconds: number = Math.floor(milliseconds / 1000);
    const hours: number = Math.floor(totalSeconds / 3600);
    const minutes: number = Math.floor((totalSeconds % 3600) / 60);
    const seconds: number = totalSeconds % 60;
    if (hours > 0) {
      return `${hours}:${Format.pad(minutes)}:${Format.pad(seconds)}`;
    }
    return `${minutes}:${Format.pad(seconds)}`;
  }

  private static pad(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  static fileSize(bytes: number): string {
    if (bytes <= 0) {
      return '';
    }
    if (bytes < 1024 * 1024) {
      return `${Math.round(bytes / 1024)} KB`;
    }
    return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  }

  /** 存储占用展示（含 0 与 GB）。 */
  static storageSize(bytes: number): string {
    if (!Number.isFinite(bytes) || bytes <= 0) {
      return '0 B';
    }
    if (bytes < 1024) {
      return `${Math.round(bytes)} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${(bytes / 1024).toFixed(1)} KB`;
    }
    if (bytes < 1024 * 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    }
    return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
  }

  static dateTime(timestamp: number): string {
    if (timestamp <= 0) {
      return '';
    }
    const date = new Date(timestamp);
    const now = new Date();
    const sameDay: boolean = date.getFullYear() === now.getFullYear() &&
      date.getMonth() === now.getMonth() && date.getDate() === now.getDate();
    if (sameDay) {
      return `今天 ${Format.pad(date.getHours())}:${Format.pad(date.getMinutes())}`;
    }
    return `${date.getFullYear()}-${Format.pad(date.getMonth() + 1)}-${Format.pad(date.getDate())}`;
  }

  static fileName(path: string): string {
    const index: number = path.lastIndexOf('/');
    const raw: string = index >= 0 ? path.substring(index + 1) : path;
    return Format.normalizeMetaText(raw);
  }

  static fileExtension(path: string): string {
    const name: string = Format.fileName(path);
    const index: number = name.lastIndexOf('.');
    return index >= 0 ? name.substring(index + 1).toLowerCase() : '';
  }

  /**
   * 元数据文本统一转换：去空白，并解开 URI 百分比编码（含双重编码）。
   * 解析 title / artist / album 等字段后都应走这里。
   */
  static normalizeMetaText(value: string): string {
    if (value.length === 0) {
      return '';
    }
    let text: string = value.trim();
    if (text.length === 0) {
      return '';
    }
    // 最多解 3 次，覆盖 %25E6… 这类双重编码
    for (let i = 0; i < 3; i++) {
      const decoded: string = Format.decodeUriText(text);
      if (decoded === text) {
        break;
      }
      text = decoded.trim();
    }
    return text;
  }

  /**
   * 解码 URI 百分比编码（如 %E6%9D%8E → 李）。
   * 选择器 URI、部分元数据会带编码；非编码文本原样返回。
   */
  static decodeUriText(value: string): string {
    if (value.length === 0 || value.indexOf('%') < 0) {
      return value;
    }
    if (!/%[0-9A-Fa-f]{2}/.test(value)) {
      return value;
    }
    try {
      // application/x-www-form-urlencoded 里空格常写成 +
      const prepared: string = value.indexOf('+') >= 0 ? value.replace(/\+/g, '%20') : value;
      return decodeURIComponent(prepared);
    } catch (error) {
      return value;
    }
  }
}
