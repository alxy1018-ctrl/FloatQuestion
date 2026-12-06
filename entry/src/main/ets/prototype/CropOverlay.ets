import { image } from '@kit.ImageKit';
import { CropRect } from './QuestionTypes';

const DEFAULT_CROP_LEFT: number = 0.06;
const DEFAULT_CROP_TOP: number = 0.12;
const DEFAULT_CROP_WIDTH: number = 0.88;
const DEFAULT_CROP_HEIGHT: number = 0.45;
const MIN_CROP_SIZE: number = 0.12;
const CANVAS_INSET: number = 18;
const HANDLE_HIT_SIZE: number = 36;
const HANDLE_HALF_SIZE: number = HANDLE_HIT_SIZE / 2;

type CropDragMode = 'move' | 'tl' | 'tr' | 'bl' | 'br';

interface DisplayRect {
  left: number;
  top: number;
  width: number;
  height: number;
}

function clampNumber(value: number, min: number, max: number): number {
  if (value < min) {
    return min;
  }
  if (value > max) {
    return max;
  }
  return value;
}

@Component
export struct CropOverlay {
  screenshot?: image.PixelMap;
  imageWidth?: number;
  imageHeight?: number;
  initialCrop?: CropRect;
  onConfirm?: (cropRect: CropRect) => void;
  onCancel?: () => void;

  @State private containerW: number = 0;
  @State private containerH: number = 0;
  @State private imgPixelW: number = 0;
  @State private imgPixelH: number = 0;
  @State private cropLeft: number = DEFAULT_CROP_LEFT;
  @State private cropTop: number = DEFAULT_CROP_TOP;
  @State private cropWidth: number = DEFAULT_CROP_WIDTH;
  @State private cropHeight: number = DEFAULT_CROP_HEIGHT;

  private dragStartLeft: number = DEFAULT_CROP_LEFT;
  private dragStartTop: number = DEFAULT_CROP_TOP;
  private dragStartWidth: number = DEFAULT_CROP_WIDTH;
  private dragStartHeight: number = DEFAULT_CROP_HEIGHT;
  private isDisposed: boolean = false;

  aboutToAppear(): void {
    this.isDisposed = false;
    this.applyInitialCrop(this.initialCrop);
    this.resolveImageDimensions();
  }

  aboutToDisappear(): void {
    this.isDisposed = true;
  }

  private applyInitialCrop(crop?: CropRect): void {
    if (
      crop !== undefined &&
      Number.isFinite(crop.left) &&
      Number.isFinite(crop.top) &&
      Number.isFinite(crop.width) &&
      Number.isFinite(crop.height)
    ) {
      const safeLeft = clampNumber(crop.left, 0, 1 - MIN_CROP_SIZE);
      const safeTop = clampNumber(crop.top, 0, 1 - MIN_CROP_SIZE);
      const safeWidth = clampNumber(crop.width, MIN_CROP_SIZE, 1 - safeLeft);
      const safeHeight = clampNumber(crop.height, MIN_CROP_SIZE, 1 - safeTop);
      this.cropLeft = safeLeft;
      this.cropTop = safeTop;
      this.cropWidth = safeWidth;
      this.cropHeight = safeHeight;
      return;
    }
    this.cropLeft = DEFAULT_CROP_LEFT;
    this.cropTop = DEFAULT_CROP_TOP;
    this.cropWidth = DEFAULT_CROP_WIDTH;
    this.cropHeight = DEFAULT_CROP_HEIGHT;
  }

  private resolveImageDimensions(): void {
    if (
      this.imageWidth !== undefined &&
      this.imageWidth > 0 &&
      this.imageHeight !== undefined &&
      this.imageHeight > 0
    ) {
      this.imgPixelW = this.imageWidth;
      this.imgPixelH = this.imageHeight;
      return;
    }

    const pixelMap = this.screenshot;
    if (pixelMap === undefined) {
      return;
    }

    try {
      const syncInfo = pixelMap.getImageInfoSync();
      if (syncInfo.size.width > 0 && syncInfo.size.height > 0) {
        this.imgPixelW = syncInfo.size.width;
        this.imgPixelH = syncInfo.size.height;
        return;
      }
    } catch (_error) {
      // Fall back to async getImageInfo below.
    }

    pixelMap.getImageInfo()
      .then((info: image.ImageInfo) => {
        if (!this.isDisposed && info.size.width > 0 && info.size.height > 0) {
          this.imgPixelW = info.size.width;
          this.imgPixelH = info.size.height;
        }
      })
      .catch(() => {
        // Ignore if PixelMap was already released.
      });
  }

  private parseLength(value: Length): number {
    if (typeof value === 'number') {
      return value;
    }
    if (typeof value === 'string') {
      const parsed = Number.parseFloat(value);
      return Number.isNaN(parsed) ? 0 : parsed;
    }
    return 0;
  }

  private getImageDisplayRect(): DisplayRect {
    const availW = this.containerW - CANVAS_INSET * 2;
    const availH = this.containerH - CANVAS_INSET * 2;
    if (availW <= 0 || availH <= 0) {
      return {
        left: 0,
        top: 0,
        width: 0,
        height: 0
      };
    }

    if (this.imgPixelW <= 0 || this.imgPixelH <= 0) {
      return {
        left: CANVAS_INSET,
        top: CANVAS_INSET,
        width: availW,
        height: availH
      };
    }

    const containerAspect = availW / availH;
    const imageAspect = this.imgPixelW / this.imgPixelH;
    let imgW = availW;
    let imgH = availH;
    if (imageAspect > containerAspect) {
      imgW = availW;
      imgH = availW / imageAspect;
    } else {
      imgH = availH;
      imgW = availH * imageAspect;
    }
    const imgLeft = CANVAS_INSET + (availW - imgW) / 2;
    const imgTop = CANVAS_INSET + (availH - imgH) / 2;
    return {
      left: imgLeft,
      top: imgTop,
      width: imgW,
      height: imgH
    };
  }

  private getBoxLeft(): number {
    const rect = this.getImageDisplayRect();
    return rect.left + this.cropLeft * rect.width;
  }

  private getBoxTop(): number {
    const rect = this.getImageDisplayRect();
    return rect.top + this.cropTop * rect.height;
  }

  private getBoxWidth(): number {
    const rect = this.getImageDisplayRect();
    return this.cropWidth * rect.width;
  }

  private getBoxHeight(): number {
    const rect = this.getImageDisplayRect();
    return this.cropHeight * rect.height;
  }

  private getTopMaskHeight(): number {
    const rect = this.getImageDisplayRect();
    return Math.max(0, this.cropTop * rect.height);
  }

  private getBottomMaskY(): number {
    const rect = this.getImageDisplayRect();
    return rect.top + (this.cropTop + this.cropHeight) * rect.height;
  }

  private getBottomMaskHeight(): number {
    const rect = this.getImageDisplayRect();
    return Math.max(0, (1 - this.cropTop - this.cropHeight) * rect.height);
  }

  private getLeftMaskWidth(): number {
    const rect = this.getImageDisplayRect();
    return Math.max(0, this.cropLeft * rect.width);
  }

  private getRightMaskX(): number {
    const rect = this.getImageDisplayRect();
    return rect.left + (this.cropLeft + this.cropWidth) * rect.width;
  }

  private getRightMaskWidth(): number {
    const rect = this.getImageDisplayRect();
    return Math.max(0, (1 - this.cropLeft - this.cropWidth) * rect.width);
  }

  private getHandlePosX(mode: CropDragMode): number {
    const rect = this.getImageDisplayRect();
    const isRight = mode === 'tr' || mode === 'br';
    const cornerX = isRight
      ? rect.left + (this.cropLeft + this.cropWidth) * rect.width
      : rect.left + this.cropLeft * rect.width;
    return cornerX - HANDLE_HALF_SIZE;
  }

  private getHandlePosY(mode: CropDragMode): number {
    const rect = this.getImageDisplayRect();
    const isBottom = mode === 'bl' || mode === 'br';
    const cornerY = isBottom
      ? rect.top + (this.cropTop + this.cropHeight) * rect.height
      : rect.top + this.cropTop * rect.height;
    return cornerY - HANDLE_HALF_SIZE;
  }

  private beginDrag(): void {
    this.dragStartLeft = this.cropLeft;
    this.dragStartTop = this.cropTop;
    this.dragStartWidth = this.cropWidth;
    this.dragStartHeight = this.cropHeight;
  }

  private updateDrag(mode: CropDragMode, offsetX: number, offsetY: number): void {
    if (!Number.isFinite(offsetX) || !Number.isFinite(offsetY)) {
      return;
    }
    const rect = this.getImageDisplayRect();
    if (rect.width <= 0 || rect.height <= 0) {
      return;
    }

    const dx = offsetX / rect.width;
    const dy = offsetY / rect.height;

    if (mode === 'move') {
      this.cropLeft = clampNumber(this.dragStartLeft + dx, 0, 1 - this.dragStartWidth);
      this.cropTop = clampNumber(this.dragStartTop + dy, 0, 1 - this.dragStartHeight);
      this.cropWidth = this.dragStartWidth;
      this.cropHeight = this.dragStartHeight;
      return;
    }

    const startRight = this.dragStartLeft + this.dragStartWidth;
    const startBottom = this.dragStartTop + this.dragStartHeight;

    if (mode === 'tl') {
      const nextLeft = clampNumber(this.dragStartLeft + dx, 0, startRight - MIN_CROP_SIZE);
      const nextTop = clampNumber(this.dragStartTop + dy, 0, startBottom - MIN_CROP_SIZE);
      this.cropLeft = nextLeft;
      this.cropTop = nextTop;
      this.cropWidth = startRight - nextLeft;
      this.cropHeight = startBottom - nextTop;
      return;
    }

    if (mode === 'tr') {
      const nextRight = clampNumber(startRight + dx, this.dragStartLeft + MIN_CROP_SIZE, 1);
      const nextTop = clampNumber(this.dragStartTop + dy, 0, startBottom - MIN_CROP_SIZE);
      this.cropLeft = this.dragStartLeft;
      this.cropTop = nextTop;
      this.cropWidth = nextRight - this.dragStartLeft;
      this.cropHeight = startBottom - nextTop;
      return;
    }

    if (mode === 'bl') {
      const nextLeft = clampNumber(this.dragStartLeft + dx, 0, startRight - MIN_CROP_SIZE);
      const nextBottom = clampNumber(startBottom + dy, this.dragStartTop + MIN_CROP_SIZE, 1);
      this.cropLeft = nextLeft;
      this.cropTop = this.dragStartTop;
      this.cropWidth = startRight - nextLeft;
      this.cropHeight = nextBottom - this.dragStartTop;
      return;
    }

    const nextRight = clampNumber(startRight + dx, this.dragStartLeft + MIN_CROP_SIZE, 1);
    const nextBottom = clampNumber(startBottom + dy, this.dragStartTop + MIN_CROP_SIZE, 1);
    this.cropLeft = this.dragStartLeft;
    this.cropTop = this.dragStartTop;
    this.cropWidth = nextRight - this.dragStartLeft;
    this.cropHeight = nextBottom - this.dragStartTop;
  }

  private resetToFullImage(): void {
    this.cropLeft = 0;
    this.cropTop = 0;
    this.cropWidth = 1;
    this.cropHeight = 1;
  }

  private buildNormalizedCropRect(): CropRect {
    const left = clampNumber(this.cropLeft, 0, 1 - MIN_CROP_SIZE);
    const top = clampNumber(this.cropTop, 0, 1 - MIN_CROP_SIZE);
    const width = clampNumber(this.cropWidth, MIN_CROP_SIZE, 1 - left);
    const height = clampNumber(this.cropHeight, MIN_CROP_SIZE, 1 - top);
    return {
      left,
      top,
      width,
      height
    };
  }

  private isFullSelection(): boolean {
    return this.cropLeft <= 0.001 &&
      this.cropTop <= 0.001 &&
      this.cropWidth >= 0.999 &&
      this.cropHeight >= 0.999;
  }

  private getSelectionHint(): string {
    if (this.isFullSelection()) {
      return '当前：全图';
    }
    const widthPct = Math.round(this.cropWidth * 100);
    const heightPct = Math.round(this.cropHeight * 100);
    return `选区：${widthPct}% × ${heightPct}%`;
  }

  @Builder
  private cornerHandle(mode: CropDragMode) {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width(16)
        .height(16)
        .backgroundColor(Color.White)
        .border({ width: 3, color: '#176B61' })
        .borderRadius(8)
    }
    .width(HANDLE_HIT_SIZE)
    .height(HANDLE_HIT_SIZE)
    .backgroundColor(Color.Transparent)
    .hitTestBehavior(HitTestMode.Block)
    .position({ x: this.getHandlePosX(mode), y: this.getHandlePosY(mode) })
    .gesture(
      PanGesture({ direction: PanDirection.All, distance: 1 })
        .onActionStart(() => {
          this.beginDrag();
        })
        .onActionUpdate((event: GestureEvent) => {
          this.updateDrag(mode, event.offsetX, event.offsetY);
        })
    )
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('拖动选框或四角调整题目区域')
          .fontSize(13)
          .fontColor('#52625F')
          .layoutWeight(1)
        Text(this.getSelectionHint())
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#176B61')
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor('#E6F4F1')
          .borderRadius(8)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Stack({ alignContent: Alignment.TopStart }) {
        if (this.screenshot !== undefined) {
          Column() {
            Image(this.screenshot)
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Contain)
              .accessibilityText('待框选的题目截图')
          }
          .width('100%')
          .height('100%')
          .padding(CANVAS_INSET)
          .hitTestBehavior(HitTestMode.None)
        }

        if (this.containerW > CANVAS_INSET * 2 && this.containerH > CANVAS_INSET * 2) {
          // Top mask
          Column()
            .width(this.getImageDisplayRect().width)
            .height(this.getTopMaskHeight())
            .position({
              x: this.getImageDisplayRect().left,
              y: this.getImageDisplayRect().top
            })
            .backgroundColor('rgba(11, 22, 20, 0.56)')
            .hitTestBehavior(HitTestMode.None)

          // Bottom mask
          Column()
            .width(this.getImageDisplayRect().width)
            .height(this.getBottomMaskHeight())
            .position({
              x: this.getImageDisplayRect().left,
              y: this.getBottomMaskY()
            })
            .backgroundColor('rgba(11, 22, 20, 0.56)')
            .hitTestBehavior(HitTestMode.None)

          // Left mask
          Column()
            .width(this.getLeftMaskWidth())
            .height(this.getBoxHeight())
            .position({
              x: this.getImageDisplayRect().left,
              y: this.getBoxTop()
            })
            .backgroundColor('rgba(11, 22, 20, 0.56)')
            .hitTestBehavior(HitTestMode.None)

          // Right mask
          Column()
            .width(this.getRightMaskWidth())
            .height(this.getBoxHeight())
            .position({
              x: this.getRightMaskX(),
              y: this.getBoxTop()
            })
            .backgroundColor('rgba(11, 22, 20, 0.56)')
            .hitTestBehavior(HitTestMode.None)

          // Movable selection frame
          Stack({ alignContent: Alignment.TopStart }) {
            // Subtle rule-of-thirds guide lines
            Column()
              .width('100%')
              .height(1)
              .position({ x: 0, y: this.getBoxHeight() / 3 })
              .backgroundColor('rgba(255, 255, 255, 0.28)')
              .hitTestBehavior(HitTestMode.None)
            Column()
              .width('100%')
              .height(1)
              .position({ x: 0, y: (this.getBoxHeight() * 2) / 3 })
              .backgroundColor('rgba(255, 255, 255, 0.28)')
              .hitTestBehavior(HitTestMode.None)
            Column()
              .width(1)
              .height('100%')
              .position({ x: this.getBoxWidth() / 3, y: 0 })
              .backgroundColor('rgba(255, 255, 255, 0.28)')
              .hitTestBehavior(HitTestMode.None)
            Column()
              .width(1)
              .height('100%')
              .position({ x: (this.getBoxWidth() * 2) / 3, y: 0 })
              .backgroundColor('rgba(255, 255, 255, 0.28)')
              .hitTestBehavior(HitTestMode.None)

            // Bright white outer border + teal inner accent border
            Column() {
              Column()
                .width('100%')
                .height('100%')
                .border({ width: 1.5, color: '#2EBFA5' })
            }
            .width('100%')
            .height('100%')
            .padding(2)
            .border({ width: 2, color: Color.White })
            .hitTestBehavior(HitTestMode.None)
          }
          .width(this.getBoxWidth())
          .height(this.getBoxHeight())
          .backgroundColor(Color.Transparent)
          .hitTestBehavior(HitTestMode.Block)
          .position({
            x: this.getBoxLeft(),
            y: this.getBoxTop()
          })
          .gesture(
            PanGesture({ direction: PanDirection.All, distance: 1 })
              .onActionStart(() => {
                this.beginDrag();
              })
              .onActionUpdate((event: GestureEvent) => {
                this.updateDrag('move', event.offsetX, event.offsetY);
              })
          )

          // Four corner resize handles (36 x 36 vp touch targets)
          this.cornerHandle('tl')
          this.cornerHandle('tr')
          this.cornerHandle('bl')
          this.cornerHandle('br')
        }
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor('#13201E')
      .borderRadius(16)
      .clip(true)
      .gesture(
        PanGesture({ direction: PanDirection.All, distance: 5 })
      )
      .onAreaChange((_oldValue: Area, newValue: Area) => {
        const nextW = this.parseLength(newValue.width);
        const nextH = this.parseLength(newValue.height);
        if (
          nextW > 0 &&
          nextH > 0 &&
          (Math.abs(nextW - this.containerW) > 0.5 || Math.abs(nextH - this.containerH) > 0.5)
        ) {
          this.containerW = nextW;
          this.containerH = nextH;
        }
      })

      Row({ space: 10 }) {
        Button('取消', { buttonStyle: ButtonStyleMode.NORMAL })
          .height(42)
          .fontSize(14)
          .fontColor('#52625F')
          .backgroundColor('#E8F0EC')
          .borderRadius(21)
          .padding({ left: 16, right: 16 })
          .onClick(() => {
            this.onCancel?.();
          })

        Button('全图', { buttonStyle: ButtonStyleMode.NORMAL })
          .height(42)
          .fontSize(14)
          .fontColor('#176B61')
          .backgroundColor('#E6F4F1')
          .borderRadius(21)
          .padding({ left: 16, right: 16 })
          .onClick(() => {
            this.resetToFullImage();
          })

        Button('确认框选并搜题')
          .layoutWeight(1)
          .height(42)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor('#176B61')
          .borderRadius(21)
          .onClick(() => {
            this.onConfirm?.(this.buildNormalizedCropRect());
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18, top: 4, bottom: 20 })
  }
}
