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
    return index >= 0 ? path.substring(index + 1) : path;
  }

  static fileExtension(path: string): string {
    const name: string = Format.fileName(path);
    const index: number = name.lastIndexOf('.');
    return index >= 0 ? name.substring(index + 1).toLowerCase() : '';
  }
}
