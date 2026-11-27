@CustomDialog
export struct PlaylistNameDialog {
  controller?: CustomDialogController;
  dialogTitle: string = '新建歌单';
  initialName: string = '';
  onConfirm: (name: string) => void = (name: string) => {};

  @State name: string = '';

  aboutToAppear(): void {
    this.name = this.initialName;
  }

  build() {
    Column({ space: 18 }) {
      Text(this.dialogTitle)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      TextInput({ text: this.name, placeholder: '歌单名称' })
        .height(44)
        .onChange((value: string) => {
          this.name = value;
        })
      Row({ space: 12 }) {
        Button('取消')
          .layoutWeight(1)
          .height(40)
          .backgroundColor('#1A000000')
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            if (this.controller !== undefined) {
              this.controller.close();
            }
          })
        Button('确定')
          .layoutWeight(1)
          .height(40)
          .enabled(this.name.trim().length > 0)
          .onClick(() => {
            const trimmed: string = this.name.trim();
            if (trimmed.length === 0) {
              return;
            }
            this.onConfirm(trimmed);
            if (this.controller !== undefined) {
              this.controller.close();
            }
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(24)
  }
}
