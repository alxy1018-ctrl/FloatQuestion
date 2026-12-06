import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  ConnectionTestResult,
  CropRect,
  QuestionRecord,
  QuestionRecordStatus
} from '../prototype/QuestionTypes';
import { ResultPanel } from '../prototype/ResultPanel';
import {
  API_KEY_CONFIGURED_KEY,
  API_KEY_MASKED_KEY,
  createSampleRecord,
  FLOATING_ENABLED_KEY,
  FLOATING_STATUS_KEY,
  floatingSearch,
  formatRecordTime,
  QUESTION_RECORDS_KEY,
  THINKING_ENABLED_KEY,
  WEB_SEARCH_ENABLED_KEY
} from '../prototype/SearchSession';

@Entry
@Component
struct Index {
  @StorageLink(FLOATING_ENABLED_KEY) @Watch('syncSwitch') private floatingEnabled: boolean = false;
  @StorageLink(FLOATING_STATUS_KEY) @Watch('onFloatingStatusChange') private floatingStatus: string = '';
  @StorageLink(QUESTION_RECORDS_KEY) @Watch('syncActiveRecord') private records: QuestionRecord[] = [];
  @StorageLink(API_KEY_CONFIGURED_KEY) private apiKeyConfigured: boolean = false;
  @StorageLink(API_KEY_MASKED_KEY) private apiKeyMasked: string = '';
  @StorageLink(THINKING_ENABLED_KEY) @Watch('syncThinkingSwitch') private thinkingEnabled: boolean = false;
  @StorageLink(WEB_SEARCH_ENABLED_KEY) @Watch('syncWebSearchSwitch') private webSearchEnabled: boolean = true;

  @State private switchOn: boolean = false;
  @State private thinkingSwitchOn: boolean = false;
  @State private webSearchSwitchOn: boolean = true;
  @State private busy: boolean = false;
  @State private localStatus: string = '';
  @State private resultOpen: boolean = false;
  @State private selectedRecordId: string = '';
  @State private sampleRecord: QuestionRecord | undefined = undefined;
  @State private activeRecord: QuestionRecord = createSampleRecord();

  @State private settingsExpanded: boolean = false;
  @State private apiKeyInput: string = '';
  @State private settingsBusy: boolean = false;
  @State private testingConnection: boolean = false;
  @State private settingsFeedback: string = '';
  @State private settingsFeedbackIsError: boolean = false;

  private userToggledSettings: boolean = false;

  aboutToAppear(): void {
    this.syncSwitch();
    this.syncThinkingSwitch();
    this.syncWebSearchSwitch();
    void this.initializeSettings();
  }

  private syncSwitch(): void {
    this.switchOn = this.floatingEnabled;
  }

  private syncThinkingSwitch(): void {
    this.thinkingSwitchOn = this.thinkingEnabled;
  }

  private syncWebSearchSwitch(): void {
    this.webSearchSwitchOn = this.webSearchEnabled;
  }

  private onFloatingStatusChange(): void {
    if (this.floatingStatus) {
      this.localStatus = '';
    }
  }

  private async initializeSettings(): Promise<void> {
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext !== undefined) {
        const context = hostContext as common.UIAbilityContext;
        await floatingSearch.initSettings(context);
      }
    } catch (_error) {
      // Keep default UI state if settings initialization fails transiently.
    }
    this.syncThinkingSwitch();
    this.syncWebSearchSwitch();
    if (!this.userToggledSettings) {
      this.settingsExpanded = !this.apiKeyConfigured;
    }
  }

  private syncActiveRecord(): void {
    if (!this.resultOpen || this.sampleRecord || !this.selectedRecordId) {
      return;
    }
    const found = this.records.find((item: QuestionRecord) => item.id === this.selectedRecordId);
    if (found) {
      this.activeRecord = found;
    } else {
      this.closeAndResetSheet();
    }
  }

  private getDisplayStatus(): string {
    if (this.localStatus) {
      return this.localStatus;
    }
    if (this.floatingStatus) {
      return this.floatingStatus;
    }
    return this.floatingEnabled ? '闪控球运行中，切到题目页点球即可静默截题。' : '';
  }

  private openRecord(record: QuestionRecord): void {
    const latest = this.records.find((item: QuestionRecord) => item.id === record.id);
    if (latest) {
      this.sampleRecord = undefined;
      this.selectedRecordId = latest.id;
      this.activeRecord = latest;
      this.resultOpen = true;
      return;
    }
    if (record.source === 'sample') {
      this.selectedRecordId = '';
      this.sampleRecord = record;
      this.activeRecord = record;
      this.resultOpen = true;
    }
  }

  private requestCloseSheet(): void {
    this.resultOpen = false;
  }

  private resetSheetState(): void {
    this.selectedRecordId = '';
    this.sampleRecord = undefined;
    this.activeRecord = createSampleRecord();
  }

  private closeAndResetSheet(): void {
    this.resultOpen = false;
    this.resetSheetState();
  }

  private deleteRecordById(id: string): void {
    if (this.selectedRecordId === id && !this.sampleRecord) {
      this.closeAndResetSheet();
    }
    floatingSearch.deleteRecord(id);
  }

  private deleteActiveRecord(): void {
    if (this.sampleRecord || !this.selectedRecordId) {
      return;
    }
    const idToDelete = this.selectedRecordId;
    this.closeAndResetSheet();
    floatingSearch.deleteRecord(idToDelete);
  }

  private clearAllRecords(): void {
    if (this.resultOpen && !this.sampleRecord) {
      this.closeAndResetSheet();
    }
    floatingSearch.clearRecords();
  }

  private async toggleFloating(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      if (this.floatingEnabled) {
        await floatingSearch.stop();
        this.localStatus = this.floatingStatus ? '' : '闪控球已关闭。';
      } else {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const message = await floatingSearch.start(context);
        this.localStatus = message !== this.floatingStatus ? message : '';
      }
    } catch (error) {
      this.localStatus = `无法切换闪控球（${(error as BusinessError).code ?? '未知错误'}）。`;
    } finally {
      this.syncSwitch();
      this.busy = false;
    }
  }

  private async handleSaveApiKey(): Promise<void> {
    if (this.settingsBusy || this.testingConnection) {
      return;
    }
    const trimmed = this.apiKeyInput.trim();
    if (trimmed.length === 0) {
      this.settingsFeedback = '请先输入 DeepSeek API Key。';
      this.settingsFeedbackIsError = true;
      return;
    }

    this.settingsBusy = true;
    this.settingsFeedback = '';
    this.settingsFeedbackIsError = false;
    try {
      const message = await floatingSearch.saveApiKey(trimmed);
      this.apiKeyInput = '';
      this.settingsFeedback = message;
      this.settingsFeedbackIsError = false;
    } catch (error) {
      const errorMessage = error instanceof Error ? error.message.trim() : '';
      const safeMessage = errorMessage.length > 0 && !errorMessage.includes(trimmed)
        ? errorMessage
        : '保存 API Key 失败，请检查后重试。';
      this.settingsFeedback = safeMessage;
      this.settingsFeedbackIsError = true;
    } finally {
      this.settingsBusy = false;
    }
  }

  private async handleTestApiKey(): Promise<void> {
    if (this.settingsBusy || this.testingConnection) {
      return;
    }
    this.testingConnection = true;
    this.settingsFeedback = '';
    this.settingsFeedbackIsError = false;
    try {
      const candidate = this.apiKeyInput.trim();
      const result: ConnectionTestResult = await floatingSearch.testApiKey(
        candidate.length > 0 ? candidate : undefined
      );
      let displayMessage = result.message;
      if (
        result.ok &&
        result.latencyMs !== undefined &&
        !displayMessage.includes('ms') &&
        !displayMessage.includes('秒')
      ) {
        displayMessage = `${displayMessage}（${result.latencyMs}ms）`;
      }
      this.settingsFeedback = displayMessage;
      this.settingsFeedbackIsError = !result.ok;
    } catch (_error) {
      this.settingsFeedback = '连通性测试失败，请检查网络连接后重试。';
      this.settingsFeedbackIsError = true;
    } finally {
      this.testingConnection = false;
    }
  }

  private async handleClearApiKey(): Promise<void> {
    if (this.settingsBusy || this.testingConnection) {
      return;
    }
    this.settingsBusy = true;
    this.settingsFeedback = '';
    this.settingsFeedbackIsError = false;
    try {
      const message = await floatingSearch.clearApiKey();
      this.apiKeyInput = '';
      this.settingsFeedback = message;
      this.settingsFeedbackIsError = false;
    } catch (error) {
      const errorMessage = error instanceof Error ? error.message.trim() : '';
      this.settingsFeedback = errorMessage.length > 0 ? errorMessage : '清除 API Key 失败，请重试。';
      this.settingsFeedbackIsError = true;
    } finally {
      this.settingsBusy = false;
    }
  }

  private async handleThinkingChange(enabled: boolean): Promise<void> {
    if (this.settingsBusy) {
      this.syncThinkingSwitch();
      return;
    }
    this.settingsBusy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await floatingSearch.setThinkingEnabled(context, enabled);
    } catch (_error) {
      this.settingsFeedback = '更新思考模式失败，请重试。';
      this.settingsFeedbackIsError = true;
    } finally {
      this.syncThinkingSwitch();
      this.settingsBusy = false;
    }
  }

  private async handleWebSearchChange(enabled: boolean): Promise<void> {
    if (this.settingsBusy) {
      this.syncWebSearchSwitch();
      return;
    }
    this.settingsBusy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await floatingSearch.setWebSearchEnabled(context, enabled);
    } catch (_error) {
      this.settingsFeedback = '更新联网搜索设置失败，请重试。';
      this.settingsFeedbackIsError = true;
    } finally {
      this.syncWebSearchSwitch();
      this.settingsBusy = false;
    }
  }

  private serializeCropRect(cropRect?: CropRect): string {
    if (cropRect === undefined) {
      return 'full';
    }
    const left = Math.round(cropRect.left * 1000);
    const top = Math.round(cropRect.top * 1000);
    const width = Math.round(cropRect.width * 1000);
    const height = Math.round(cropRect.height * 1000);
    return `${left}_${top}_${width}_${height}`;
  }

  private hasCustomCrop(cropRect?: CropRect): boolean {
    if (cropRect === undefined) {
      return false;
    }
    return !(
      cropRect.left <= 0.001 &&
      cropRect.top <= 0.001 &&
      cropRect.width >= 0.999 &&
      cropRect.height >= 0.999
    );
  }

  // Include mutable fields in key because QuestionRecord is an interface (not @Observed),
  // so ArkUI ForEach refreshes the item card live during streaming, retries, and re-cropping.
  private getRecordRenderKey(item: QuestionRecord): string {
    const shortAnswer = item.answer ? item.answer.shortAnswer : '';
    const answerLen = item.answer ? item.answer.answer.length : 0;
    const questionLen = item.answer ? item.answer.questionText.length : 0;
    const analysisLen = item.answer ? item.answer.analysis.length : 0;
    const reasoningLen = item.answer && item.answer.reasoning ? item.answer.reasoning.length : 0;
    const usedWebSearch = item.answer?.usedWebSearch === true ? '1' : '0';
    const hasScreenshot = item.screenshot ? '1' : '0';
    const elapsedText = item.elapsedMs !== undefined ? `${item.elapsedMs}` : '';
    const modelText = item.modelName ?? '';
    const cropKey = this.serializeCropRect(item.cropRect);
    return `${item.id}_${item.status}_${item.statusMessage}_${shortAnswer}_${answerLen}_${questionLen}_${analysisLen}_${reasoningLen}_${usedWebSearch}_${hasScreenshot}_${elapsedText}_${modelText}_${cropKey}`;
  }

  private getSourceLabel(source: 'ball' | 'trial' | 'sample'): string {
    if (source === 'ball') {
      return '闪控球';
    }
    if (source === 'trial') {
      return '试拍';
    }
    return '例题';
  }

  private getStatusLabel(status: QuestionRecordStatus): string {
    if (status === 'capturing') {
      return '截屏中';
    }
    if (status === 'solving') {
      return '识题中';
    }
    if (status === 'done') {
      return '已出答案';
    }
    return '失败';
  }

  private getStatusTextColor(status: QuestionRecordStatus): string {
    if (status === 'capturing') {
      return '#1E5C8A';
    }
    if (status === 'solving') {
      return '#9A5B13';
    }
    if (status === 'done') {
      return '#176B61';
    }
    return '#B43C3C';
  }

  private getStatusBgColor(status: QuestionRecordStatus): string {
    if (status === 'capturing') {
      return '#EBF4FA';
    }
    if (status === 'solving') {
      return '#FFF4E5';
    }
    if (status === 'done') {
      return '#E6F4F1';
    }
    return '#FDECEC';
  }

  private getRecordSummary(item: QuestionRecord): string {
    if ((item.status === 'done' || item.status === 'solving') && item.answer) {
      const shortText = item.answer.shortAnswer.trim();
      if (shortText.length > 0) {
        return shortText;
      }
      const answerText = item.answer.answer.trim();
      if (answerText.length > 0) {
        return answerText;
      }
      if (item.answer.reasoning && item.answer.reasoning.trim().length > 0) {
        return 'DeepSeek 正在思考推导…';
      }
    }
    return item.statusMessage || this.getStatusLabel(item.status);
  }

  private getApiKeyBadgeText(): string {
    if (!this.apiKeyConfigured) {
      return '未配置';
    }
    if (this.apiKeyMasked.trim().length > 0) {
      return `已配置 · ${this.apiKeyMasked}`;
    }
    return '已配置';
  }

  @Builder
  private resultSheet() {
    ResultPanel({
      record: this.activeRecord,
      onClose: () => {
        this.requestCloseSheet();
      },
      onDelete: this.sampleRecord ? undefined : () => {
        this.deleteActiveRecord();
      },
      onRetry: this.sampleRecord ? undefined : (cropRect?: CropRect, useFullImage?: boolean) => {
        const targetId = this.selectedRecordId;
        if (targetId) {
          void floatingSearch.retryRecord(targetId, cropRect, useFullImage);
        }
      }
    })
  }

  @Builder
  private deepSeekSettingsCard() {
    Column({ space: 14 }) {
      Row({ space: 8 }) {
        Text('DeepSeek 设置')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor('#132D29')
        Text(this.getApiKeyBadgeText())
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.apiKeyConfigured ? '#176B61' : '#9A5B13')
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor(this.apiKeyConfigured ? '#E6F4F1' : '#FFF4E5')
          .borderRadius(8)
          .constraintSize({ maxWidth: 160 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Text(this.settingsExpanded ? '收起' : '展开')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor('#176B61')
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.userToggledSettings = true;
        this.settingsExpanded = !this.settingsExpanded;
      })

      if (this.settingsExpanded) {
        Column({ space: 12 }) {
          Text('直连官方 deepseek-flash 视觉模型，支持按需联网检索，API Key 仅保存在本机安全存储。')
            .fontSize(13)
            .lineHeight(19)
            .fontColor('#52625F')

          TextInput({
            placeholder: '输入 DeepSeek API Key（sk-...）',
            text: this.apiKeyInput
          })
            .type(InputType.Password)
            .enableAutoFill(false)
            .width('100%')
            .height(44)
            .fontSize(14)
            .fontColor('#132D29')
            .placeholderColor('#8A9A96')
            .caretColor('#176B61')
            .backgroundColor('#F3F8F6')
            .borderRadius(12)
            .enabled(!this.settingsBusy && !this.testingConnection)
            .onChange((value: string) => {
              this.apiKeyInput = value;
            })

          Row({ space: 12 }) {
            Column({ space: 4 }) {
              Text('思考模式')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor('#132D29')
              Text('默认关闭以加快首字速度，复杂推导题可开启')
                .fontSize(12)
                .lineHeight(18)
                .fontColor('#52625F')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Toggle({ type: ToggleType.Switch, isOn: this.thinkingSwitchOn })
              .selectedColor('#176B61')
              .accessibilityText('思考模式')
              .enabled(!this.settingsBusy)
              .onChange((enabled: boolean) => {
                if (enabled !== this.thinkingEnabled) {
                  this.thinkingSwitchOn = enabled;
                  void this.handleThinkingChange(enabled);
                }
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .backgroundColor('#F8FBF9')
          .borderRadius(12)

          Row({ space: 12 }) {
            Column({ space: 4 }) {
              Text('联网搜索')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor('#132D29')
              Text('默认开启，超出知识库时间或涉最新事实时自动联网核查')
                .fontSize(12)
                .lineHeight(18)
                .fontColor('#52625F')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Toggle({ type: ToggleType.Switch, isOn: this.webSearchSwitchOn })
              .selectedColor('#176B61')
              .accessibilityText('联网搜索')
              .enabled(!this.settingsBusy)
              .onChange((enabled: boolean) => {
                if (enabled !== this.webSearchEnabled) {
                  this.webSearchSwitchOn = enabled;
                  void this.handleWebSearchChange(enabled);
                }
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .backgroundColor('#F8FBF9')
          .borderRadius(12)

          Row({ space: 8 }) {
            Button('保存 Key')
              .layoutWeight(1)
              .height(40)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
              .backgroundColor('#176B61')
              .borderRadius(20)
              .padding({ left: 8, right: 8 })
              .enabled(!this.settingsBusy && !this.testingConnection)
              .onClick(() => {
                void this.handleSaveApiKey();
              })

            Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
              Row({ space: 4 }) {
                if (this.testingConnection) {
                  LoadingProgress()
                    .width(14)
                    .height(14)
                    .color('#176B61')
                }
                Text(this.testingConnection ? '测试中…' : '测试连通性')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#176B61')
                  .maxLines(1)
              }
              .alignItems(VerticalAlign.Center)
            }
            .layoutWeight(this.apiKeyConfigured ? 1.25 : 1)
            .height(40)
            .padding({ left: 8, right: 8 })
            .backgroundColor(Color.White)
            .border({ width: 1, color: '#176B61' })
            .enabled(!this.settingsBusy && !this.testingConnection)
            .onClick(() => {
              void this.handleTestApiKey();
            })

            if (this.apiKeyConfigured) {
              Button('清除 Key', { buttonStyle: ButtonStyleMode.NORMAL })
                .layoutWeight(0.88)
                .height(40)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor('#B43C3C')
                .backgroundColor('#FDECEC')
                .borderRadius(20)
                .padding({ left: 8, right: 8 })
                .enabled(!this.settingsBusy && !this.testingConnection)
                .onClick(() => {
                  void this.handleClearApiKey();
                })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.settingsFeedback.length > 0) {
            Text(this.settingsFeedback)
              .fontSize(13)
              .lineHeight(19)
              .fontColor(this.settingsFeedbackIsError ? '#B43C3C' : '#176B61')
              .width('100%')
              .padding({ left: 12, right: 12, top: 9, bottom: 9 })
              .backgroundColor(this.settingsFeedbackIsError ? '#FDECEC' : '#E6F4F1')
              .borderRadius(10)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding(18)
    .width('100%')
    .backgroundColor(Color.White)
    .borderRadius(20)
  }

  @Builder
  private recordCard(item: QuestionRecord) {
    Row({ space: 12 }) {
      if (item.screenshot) {
        Image(item.screenshot)
          .width(72)
          .height(96)
          .objectFit(ImageFit.Cover)
          .accessibilityText('题目缩略图')
          .backgroundColor('#E8F0EC')
          .borderRadius(10)
      } else {
        Column({ space: 4 }) {
          if (item.status === 'capturing' || item.status === 'solving') {
            LoadingProgress()
              .width(20)
              .height(20)
              .color('#176B61')
          }
          Text((item.status === 'capturing' || item.status === 'solving') ? '截屏中' : '无截图')
            .fontSize(11)
            .fontColor('#748682')
        }
        .width(72)
        .height(96)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('#E8F0EC')
        .borderRadius(10)
      }

      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text(`第 ${item.sequence} 题`)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#132D29')
          Text(this.getSourceLabel(item.source))
            .fontSize(11)
            .fontColor('#52625F')
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor('#EFF5F1')
            .borderRadius(6)
          if (this.hasCustomCrop(item.cropRect)) {
            Text('已框选')
              .fontSize(11)
              .fontColor('#176B61')
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor('#E6F4F1')
              .borderRadius(6)
          }
          Blank()
          Text(this.getStatusLabel(item.status))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.getStatusTextColor(item.status))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor(this.getStatusBgColor(item.status))
            .borderRadius(8)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.getRecordSummary(item))
          .fontSize(14)
          .lineHeight(20)
          .fontColor(item.status === 'error' ? '#B43C3C' : '#3F534F')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Row() {
          Text(formatRecordTime(item.createdAt))
            .fontSize(12)
            .fontColor('#748682')
            .layoutWeight(1)
          Button('删除', { buttonStyle: ButtonStyleMode.TEXTUAL })
            .fontSize(13)
            .fontColor('#8A6363')
            .height(28)
            .padding({ left: 8, right: 4, top: 0, bottom: 0 })
            .onClick(() => {
              this.deleteRecordById(item.id);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(14)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(Color.White)
    .borderRadius(20)
    .onClick(() => {
      this.openRecord(item);
    })
  }

  build() {
    Scroll() {
      Column({ space: 18 }) {
        Column({ space: 6 }) {
          Text('浮窗搜题')
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor('#132D29')
          Text('点击闪控球静默截题，切回本页查看答案')
            .fontSize(14)
            .fontColor('#52625F')
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Column({ space: 12 }) {
          Row({ space: 12 }) {
            Column({ space: 6 }) {
              Text('跨应用闪控球')
                .fontSize(18)
                .fontWeight(FontWeight.Medium)
                .fontColor('#132D29')
              Text('开启后切到题目页点闪控球截屏，原应用保持不动，球上显示进度与简短结论')
                .fontSize(13)
                .lineHeight(20)
                .fontColor('#52625F')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Toggle({ type: ToggleType.Switch, isOn: this.switchOn })
              .selectedColor('#176B61')
              .accessibilityText('跨应用闪控球')
              .enabled(!this.busy)
              .onChange((enabled: boolean) => {
                if (enabled !== this.floatingEnabled) {
                  this.switchOn = enabled;
                  void this.toggleFloating();
                }
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.getDisplayStatus()) {
            Row({ space: 8 }) {
              Circle({ width: 8, height: 8 })
                .fill(this.floatingEnabled ? '#176B61' : '#95A5A2')
              Text(this.getDisplayStatus())
                .fontSize(13)
                .lineHeight(19)
                .fontColor('#3F534F')
                .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .backgroundColor('#F3F8F6')
            .borderRadius(12)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(18)
        .width('100%')
        .backgroundColor(Color.White)
        .borderRadius(20)

        this.deepSeekSettingsCard()

        Column({ space: 12 }) {
          Row() {
            Text(`搜题记录（${this.records.length}）`)
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor('#132D29')
              .layoutWeight(1)
            if (this.records.length > 0) {
              Button('清空', { buttonStyle: ButtonStyleMode.TEXTUAL })
                .fontSize(14)
                .fontColor('#176B61')
                .height(30)
                .padding({ left: 8, right: 4, top: 0, bottom: 0 })
                .onClick(() => {
                  this.clearAllRecords();
                })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.records.length === 0) {
            Column() {
              Text('暂无搜题记录。开启上方闪控球后，在其他应用点球即可静默截题。')
                .fontSize(14)
                .lineHeight(22)
                .fontColor('#52625F')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(18)
            .backgroundColor(Color.White)
            .borderRadius(20)
          } else {
            Column({ space: 12 }) {
              ForEach(
                this.records,
                (item: QuestionRecord) => {
                  this.recordCard(item);
                },
                (item: QuestionRecord) => this.getRecordRenderKey(item)
              )
            }
            .width('100%')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 20, right: 20, top: 24, bottom: 28 })
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor('#EFF5F1')
    .bindSheet($$this.resultOpen, this.resultSheet(), {
      height: '85%',
      dragBar: true,
      showClose: false,
      enableOutsideInteractive: false,
      backgroundColor: '#F8FBF9',
      onDisappear: () => {
        this.resultOpen = false;
        this.resetSheetState();
      }
    })
  }
}
