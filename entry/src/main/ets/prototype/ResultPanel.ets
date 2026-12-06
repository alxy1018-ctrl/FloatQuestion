import { CropOverlay } from './CropOverlay';
import { CropRect, QuestionRecord, QuestionRecordStatus, SolvedAnswer } from './QuestionTypes';
import { formatRecordTime } from './SearchSession';

@Component
export struct ResultPanel {
  @Link @Watch('onRecordChanged') record: QuestionRecord;
  onClose?: () => void;
  onDelete?: () => void;
  onRetry?: (cropRect?: CropRect, useFullImage?: boolean) => void;

  @State private cropping: boolean = false;
  @State private reasoningExpanded: boolean = false;

  private lastRecordId: string = '';

  aboutToAppear(): void {
    this.lastRecordId = this.record.id;
  }

  private onRecordChanged(): void {
    if (this.record.id !== this.lastRecordId) {
      this.lastRecordId = this.record.id;
      this.cropping = false;
      this.reasoningExpanded = false;
    } else if (this.cropping && this.record.screenshot === undefined) {
      this.cropping = false;
    }
  }

  private getHeaderTitle(): string {
    if (this.record.source === 'sample') {
      return '内置例题';
    }
    const sourceText = this.record.source === 'ball' ? '闪控球' : '试拍';
    return `第 ${this.record.sequence} 题 · ${sourceText}`;
  }

  private getHeaderSubtitle(): string {
    if (this.cropping) {
      return '调整选框精准定位题目区域';
    }
    const timeText = formatRecordTime(this.record.createdAt);
    if (this.record.source === 'sample') {
      return `示例预览 · ${timeText}`;
    }
    if (this.record.imageWidth && this.record.imageHeight) {
      return `${timeText} · ${this.record.imageWidth} × ${this.record.imageHeight}`;
    }
    return timeText;
  }

  private isInProgress(status: QuestionRecordStatus): boolean {
    return status === 'capturing' || status === 'solving';
  }

  private getStatusTextColor(status: QuestionRecordStatus): string {
    if (status === 'done') {
      return '#176B61';
    }
    if (status === 'error') {
      return '#B43C3C';
    }
    return '#9A5B13';
  }

  private getStatusBgColor(status: QuestionRecordStatus): string {
    if (status === 'done') {
      return '#E6F4F1';
    }
    if (status === 'error') {
      return '#FDECEC';
    }
    return '#FFF4E5';
  }

  private getDefaultStatusMessage(status: QuestionRecordStatus): string {
    if (status === 'capturing') {
      return '正在截取屏幕题目…';
    }
    if (status === 'solving') {
      return '正在调用 DeepSeek 识题与解题…';
    }
    if (status === 'done') {
      return '已完成识题与解析';
    }
    return '本次截屏或识题未成功';
  }

  private isFullCropRect(cropRect: CropRect): boolean {
    return cropRect.left <= 0.001 &&
      cropRect.top <= 0.001 &&
      cropRect.width >= 0.999 &&
      cropRect.height >= 0.999;
  }

  private hasCustomCrop(): boolean {
    const crop = this.record.cropRect;
    return crop !== undefined && !this.isFullCropRect(crop);
  }

  private hasReasoning(answer?: SolvedAnswer): boolean {
    return answer !== undefined &&
      answer.reasoning !== undefined &&
      answer.reasoning.trim().length > 0;
  }

  private hasMainAnswerText(answer?: SolvedAnswer): boolean {
    if (answer === undefined) {
      return false;
    }
    return answer.answer.trim().length > 0 || answer.shortAnswer.trim().length > 0;
  }

  private hasQuestionText(answer?: SolvedAnswer): boolean {
    return answer !== undefined && answer.questionText.trim().length > 0;
  }

  private hasAnalysisText(answer?: SolvedAnswer): boolean {
    return answer !== undefined && answer.analysis.trim().length > 0;
  }

  private hasAnyAnswerContent(answer?: SolvedAnswer): boolean {
    return this.hasMainAnswerText(answer) ||
      this.hasQuestionText(answer) ||
      this.hasAnalysisText(answer) ||
      this.hasReasoning(answer);
  }

  private getPrimaryAnswerText(answer?: SolvedAnswer): string {
    if (answer === undefined) {
      return '';
    }
    const fullAnswer = answer.answer.trim();
    if (fullAnswer.length > 0) {
      return fullAnswer;
    }
    return answer.shortAnswer.trim();
  }

  private getModelBadgeName(): string {
    if (this.record.modelName && this.record.modelName.trim().length > 0) {
      return this.record.modelName.trim();
    }
    return 'deepseek-flash';
  }

  private usedWebSearch(): boolean {
    return this.record.answer?.usedWebSearch === true;
  }

  private getStreamingBadgeText(): string {
    const model = this.getModelBadgeName();
    if (this.usedWebSearch()) {
      return `${model} · 已联网 · 流式输出中…`;
    }
    return `${model} · 流式输出中…`;
  }

  private getDoneBadgeText(): string {
    if (this.record.source === 'sample') {
      return '内置例题 · 本地静态演示';
    }
    const parts: string[] = [this.getModelBadgeName()];
    if (this.usedWebSearch()) {
      parts.push('已联网');
    }
    if (this.record.elapsedMs !== undefined && this.record.elapsedMs > 0) {
      const seconds = (this.record.elapsedMs / 1000).toFixed(1);
      parts.push(`${seconds}s`);
    }
    return parts.join(' · ');
  }

  private canRetryRecord(): boolean {
    return this.onRetry !== undefined &&
      this.record.source !== 'sample' &&
      this.record.screenshot !== undefined;
  }

  private handleCropConfirm(cropRect: CropRect): void {
    this.cropping = false;
    this.reasoningExpanded = false;
    if (this.isFullCropRect(cropRect)) {
      this.onRetry?.(undefined, true);
    } else {
      this.onRetry?.(cropRect, false);
    }
  }

  private handleRetryAction(): void {
    this.reasoningExpanded = false;
    this.onRetry?.(undefined, false);
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text(this.getHeaderTitle())
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor('#132D29')
          Text(this.getHeaderSubtitle())
            .fontSize(12)
            .fontColor('#52625F')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.onClose) {
          Button('关闭', { buttonStyle: ButtonStyleMode.TEXTUAL })
            .fontSize(15)
            .fontColor('#176B61')
            .onClick(() => {
              this.onClose?.();
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 20, right: 12, top: 8, bottom: 10 })

      if (this.cropping && this.record.screenshot !== undefined) {
        Column() {
          CropOverlay({
            screenshot: this.record.screenshot,
            imageWidth: this.record.imageWidth,
            imageHeight: this.record.imageHeight,
            initialCrop: this.record.cropRect,
            onConfirm: (cropRect: CropRect) => {
              this.handleCropConfirm(cropRect);
            },
            onCancel: () => {
              this.cropping = false;
            }
          })
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        Scroll() {
          Column({ space: 14 }) {
            Row({ space: 8 }) {
              if (this.isInProgress(this.record.status)) {
                LoadingProgress()
                  .width(18)
                  .height(18)
                  .color(this.getStatusTextColor(this.record.status))
              }
              Text(this.record.statusMessage || this.getDefaultStatusMessage(this.record.status))
                .fontSize(13)
                .lineHeight(19)
                .fontColor(this.getStatusTextColor(this.record.status))
                .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .padding({ left: 14, right: 14, top: 10, bottom: 10 })
            .backgroundColor(this.getStatusBgColor(this.record.status))
            .borderRadius(12)

            if (this.record.screenshot !== undefined) {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  Text('题目截图')
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#52625F')
                  if (this.hasCustomCrop()) {
                    Text('已框选区域')
                      .fontSize(11)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#176B61')
                      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                      .backgroundColor('#E6F4F1')
                      .borderRadius(6)
                  }
                  Blank()
                  if (this.canRetryRecord()) {
                    Button('重新框题', { buttonStyle: ButtonStyleMode.NORMAL })
                      .height(28)
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#176B61')
                      .backgroundColor('#E6F4F1')
                      .borderRadius(14)
                      .padding({ left: 10, right: 10, top: 0, bottom: 0 })
                      .onClick(() => {
                        this.cropping = true;
                      })
                    Button('重搜', { buttonStyle: ButtonStyleMode.NORMAL })
                      .height(28)
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#176B61')
                      .backgroundColor('#EFF5F1')
                      .borderRadius(14)
                      .padding({ left: 10, right: 10, top: 0, bottom: 0 })
                      .onClick(() => {
                        this.handleRetryAction();
                      })
                  }
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                Image(this.record.screenshot)
                  .width('100%')
                  .height(240)
                  .objectFit(ImageFit.Contain)
                  .accessibilityText('题目截图')
                  .backgroundColor('#E8F0EC')
                  .borderRadius(12)
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(14)
              .backgroundColor(Color.White)
              .borderRadius(16)
            }

            if (
              (this.record.status === 'done' || this.record.status === 'solving') &&
              this.hasAnyAnswerContent(this.record.answer)
            ) {
              Column({ space: 14 }) {
                if (this.record.status === 'solving') {
                  Row({ space: 6 }) {
                    LoadingProgress()
                      .width(14)
                      .height(14)
                      .color('#176B61')
                    Text(this.getStreamingBadgeText())
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#176B61')
                  }
                  .alignItems(VerticalAlign.Center)
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                  .backgroundColor('#E6F4F1')
                  .borderRadius(8)
                } else {
                  Text(this.getDoneBadgeText())
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#176B61')
                    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                    .backgroundColor('#E6F4F1')
                    .borderRadius(8)
                }

                if (this.hasReasoning(this.record.answer)) {
                  Column({ space: 8 }) {
                    Row({ space: 8 }) {
                      Text('思考过程')
                        .fontSize(13)
                        .fontWeight(FontWeight.Medium)
                        .fontColor('#176B61')
                      if (
                        this.record.status === 'solving' &&
                        !this.hasMainAnswerText(this.record.answer)
                      ) {
                        Text('推导中…')
                          .fontSize(11)
                          .fontColor('#9A5B13')
                      }
                      Blank()
                      Text(this.reasoningExpanded ? '收起' : '展开')
                        .fontSize(12)
                        .fontColor('#52625F')
                    }
                    .width('100%')
                    .alignItems(VerticalAlign.Center)

                    if (this.reasoningExpanded) {
                      Divider()
                        .color('#DCE8E3')
                      Text(this.record.answer?.reasoning ?? '')
                        .fontSize(13)
                        .lineHeight(21)
                        .fontColor('#52625F')
                        .width('100%')
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .width('100%')
                  .padding(12)
                  .backgroundColor('#F3F8F6')
                  .borderRadius(12)
                  .onClick(() => {
                    this.reasoningExpanded = !this.reasoningExpanded;
                  })
                }

                if (this.hasMainAnswerText(this.record.answer)) {
                  Text(this.getPrimaryAnswerText(this.record.answer))
                    .fontSize(22)
                    .fontWeight(FontWeight.Bold)
                    .lineHeight(30)
                    .fontColor('#132D29')
                } else if (this.record.status === 'solving') {
                  Text('模型正在整理最终答案，请稍候…')
                    .fontSize(14)
                    .lineHeight(21)
                    .fontColor('#52625F')
                }

                if (
                  this.hasMainAnswerText(this.record.answer) &&
                  (this.hasQuestionText(this.record.answer) || this.hasAnalysisText(this.record.answer))
                ) {
                  Divider()
                    .color('#E8F0EC')
                }

                if (this.hasQuestionText(this.record.answer)) {
                  Column({ space: 6 }) {
                    Text('题目')
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#176B61')
                    Text(this.record.answer?.questionText ?? '')
                      .fontSize(16)
                      .lineHeight(24)
                      .fontColor('#132D29')
                  }
                  .alignItems(HorizontalAlign.Start)
                  .width('100%')
                }

                if (this.hasAnalysisText(this.record.answer)) {
                  Column({ space: 6 }) {
                    Text('解析')
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#176B61')
                    Text(this.record.answer?.analysis ?? '')
                      .fontSize(16)
                      .lineHeight(25)
                      .fontColor('#132D29')
                  }
                  .alignItems(HorizontalAlign.Start)
                  .width('100%')
                }
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(18)
              .backgroundColor(Color.White)
              .borderRadius(16)
            } else if (this.record.status === 'error') {
              Column({ space: 12 }) {
                Text('未能完成本次搜题')
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#B43C3C')
                Text(this.record.statusMessage || '截屏或识题过程中出现异常。')
                  .fontSize(15)
                  .lineHeight(22)
                  .fontColor('#132D29')
                Text(
                  this.record.screenshot !== undefined
                    ? '截图已保留，可在首页检查 DeepSeek 设置后点击重新识别，或重新框选题目区域。'
                    : '请检查是否已授予截屏权限，或确认目标页面未开启系统防截屏保护后重新点球尝试。'
                )
                  .fontSize(13)
                  .lineHeight(20)
                  .fontColor('#52625F')

                if (this.canRetryRecord()) {
                  Row({ space: 10 }) {
                    Button('重新识别')
                      .layoutWeight(1)
                      .height(40)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Color.White)
                      .backgroundColor('#176B61')
                      .borderRadius(20)
                      .onClick(() => {
                        this.handleRetryAction();
                      })
                    Button('重新框题', { buttonStyle: ButtonStyleMode.NORMAL })
                      .height(40)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#176B61')
                      .backgroundColor('#E6F4F1')
                      .borderRadius(20)
                      .padding({ left: 16, right: 16 })
                      .onClick(() => {
                        this.cropping = true;
                      })
                  }
                  .width('100%')
                  .margin({ top: 2 })
                }
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(18)
              .backgroundColor(Color.White)
              .borderRadius(16)
              .border({ width: 1, color: '#F5D5D5' })
            } else if (this.isInProgress(this.record.status)) {
              Column({ space: 10 }) {
                Row({ space: 10 }) {
                  LoadingProgress()
                    .width(22)
                    .height(22)
                    .color('#176B61')
                  Text(this.record.status === 'capturing' ? '正在截取屏幕题目…' : '正在等待 DeepSeek 首字响应…')
                    .fontSize(16)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#132D29')
                }
                .alignItems(VerticalAlign.Center)

                Text('答案与解析会实时流式呈现，无需关闭当前面板。')
                  .fontSize(14)
                  .lineHeight(22)
                  .fontColor('#52625F')
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(18)
              .backgroundColor(Color.White)
              .borderRadius(16)
            } else {
              Column({ space: 10 }) {
                Text('暂无可展示的答案内容')
                  .fontSize(16)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#132D29')
                Text('请点击上方重新框题或重搜再次识别。')
                  .fontSize(14)
                  .lineHeight(21)
                  .fontColor('#52625F')
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(18)
              .backgroundColor(Color.White)
              .borderRadius(16)
            }

            if (this.onDelete && this.record.source !== 'sample') {
              Button('删除此条记录', { buttonStyle: ButtonStyleMode.TEXTUAL })
                .width('100%')
                .fontSize(14)
                .fontColor('#B43C3C')
                .margin({ top: 4 })
                .onClick(() => {
                  this.onDelete?.();
                })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ left: 18, right: 18, top: 4, bottom: 28 })
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F8FBF9')
  }
}
