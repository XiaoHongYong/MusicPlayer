@Component
export struct CoverImage {
  @Prop path: string = '';
  @Prop coverSize: number = 48;
  radius: number = 8;

  build() {
    Stack() {
      if (this.path.length > 0) {
        Image(`file://${this.path}`)
          .width(this.coverSize)
          .height(this.coverSize)
          .objectFit(ImageFit.Cover)
          .borderRadius(this.radius)
      } else {
        Column() {
          Image($r('app.media.ic_album'))
            .width(this.coverSize * 0.5)
            .height(this.coverSize * 0.5)
            .fillColor('#E6FFFFFF')
            .draggable(false)
        }
        .width(this.coverSize)
        .height(this.coverSize)
        .justifyContent(FlexAlign.Center)
        .borderRadius(this.radius)
        .linearGradient({
          angle: 145,
          colors: [['#5C6478', 0.0], ['#2A2E3A', 1.0]]
        })
      }
    }
    .width(this.coverSize)
    .height(this.coverSize)
    .borderRadius(this.radius)
    .clip(true)
  }
}
