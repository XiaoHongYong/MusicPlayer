/**
 * 图标使用 Material Design Icons（Apache-2.0），按主题色重新着色。
 * 见工程根目录 THIRD_PARTY_NOTICES.md。
 */
@Component
export struct AppIcon {
  @Prop source: Resource = $r('app.media.ic_album');
  @Prop iconSize: number = 24;
  @Prop color: ResourceColor = '#FFFFFF';
  @Prop disabled: boolean = false;
  label: string = '';
  hitSize: number = 0;
  onTap: () => void = () => {};

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Image(this.source)
        .width(this.iconSize)
        .height(this.iconSize)
        .objectFit(ImageFit.Contain)
        .fillColor(this.color)
        .draggable(false)
    }
    .width(this.hitSize > 0 ? this.hitSize : this.iconSize)
    .height(this.hitSize > 0 ? this.hitSize : this.iconSize)
    .opacity(this.disabled ? 0.3 : 1)
    .onClick(() => {
      if (!this.disabled) {
        this.onTap();
      }
    })
    .accessibilityText(this.label)
  }
}

@Component
export struct VolumeIcon {
  @Prop level: number = 1;
  @Prop iconSize: number = 24;
  @Prop color: ResourceColor = '#FFFFFF';
  label: string = '';
  hitSize: number = 0;
  onTap: () => void = () => {};

  private source(): Resource {
    if (this.level <= 0.01) {
      return $r('app.media.ic_volume_off');
    }
    if (this.level <= 0.5) {
      return $r('app.media.ic_volume_down');
    }
    return $r('app.media.ic_volume_up');
  }

  build() {
    AppIcon({
      source: this.source(),
      iconSize: this.iconSize,
      color: this.color,
      label: this.label,
      hitSize: this.hitSize,
      onTap: this.onTap
    })
  }
}

@Component
export struct QueueIcon {
  @Prop iconSize: number = 24;
  @Prop color: ResourceColor = '#FFFFFF';
  label: string = '';
  hitSize: number = 0;
  onTap: () => void = () => {};

  build() {
    AppIcon({
      source: $r('app.media.ic_queue_music'),
      iconSize: this.iconSize,
      color: this.color,
      label: this.label,
      hitSize: this.hitSize,
      onTap: this.onTap
    })
  }
}

@Component
export struct LyricsIcon {
  @Prop iconSize: number = 24;
  @Prop color: ResourceColor = '#FFFFFF';
  label: string = '';
  hitSize: number = 0;
  onTap: () => void = () => {};

  build() {
    AppIcon({
      source: $r('app.media.ic_lyrics'),
      iconSize: this.iconSize,
      color: this.color,
      label: this.label,
      hitSize: this.hitSize,
      onTap: this.onTap
    })
  }
}

@Component
export struct CoverIcon {
  @Prop iconSize: number = 24;
  @Prop color: ResourceColor = '#FFFFFF';
  label: string = '';
  hitSize: number = 0;
  onTap: () => void = () => {};

  build() {
    AppIcon({
      source: $r('app.media.ic_album'),
      iconSize: this.iconSize,
      color: this.color,
      label: this.label,
      hitSize: this.hitSize,
      onTap: this.onTap
    })
  }
}

@Component
export struct HeartIcon {
  @Prop filled: boolean = false;
  @Prop iconSize: number = 24;
  @Prop color: ResourceColor = '#FFFFFF';
  label: string = '';
  hitSize: number = 0;
  onTap: () => void = () => {};

  build() {
    AppIcon({
      source: this.filled ? $r('app.media.ic_favorite') : $r('app.media.ic_favorite_border'),
      iconSize: this.iconSize,
      color: this.color,
      label: this.label,
      hitSize: this.hitSize,
      onTap: this.onTap
    })
  }
}
