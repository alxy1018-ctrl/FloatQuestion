import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { floatingBall, screenshot } from '@kit.ArkUI';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError, Callback } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import {
  clearApiKey as clearStoredApiKey,
  loadApiKey as loadStoredApiKey,
  loadThinkingEnabled,
  loadWebSearchEnabled,
  maskApiKey,
  saveApiKey as saveStoredApiKey,
  saveThinkingEnabled,
  saveWebSearchEnabled
} from './ApiKeyStore';
import {
  DeepSeekError,
  DeepSeekRuntimeConfig,
  DeepSeekSolver,
  testDeepSeekConnection
} from './DeepSeekClient';
import {
  ConnectionTestResult,
  CropRect,
  QuestionRecord,
  QuestionRecordStatus,
  QuestionSolver,
  SolveCancelSignal,
  SolvedAnswer,
  SolveOptions
} from './QuestionTypes';

export const CAPTURE_PERMISSION: Permissions = 'ohos.permission.CUSTOM_SCREEN_CAPTURE';
export const QUESTION_RECORDS_KEY: string = 'questionRecords';
export const FLOATING_ENABLED_KEY: string = 'floatingSearchEnabled';
export const FLOATING_STATUS_KEY: string = 'floatingSearchStatus';
export const API_KEY_CONFIGURED_KEY: string = 'deepseekApiKeyConfigured';
export const API_KEY_MASKED_KEY: string = 'deepseekApiKeyMasked';
export const THINKING_ENABLED_KEY: string = 'deepseekThinkingEnabled';
export const WEB_SEARCH_ENABLED_KEY: string = 'deepseekWebSearchEnabled';

const BALL_PERMISSION: Permissions = 'ohos.permission.USE_FLOAT_BALL';
const MAX_RECORDS: number = 20;
const MAX_FLOATING_BALL_BYTES: number = 64;
const PIXEL_MAP_RELEASE_DELAY_MS: number = 600;
const STREAM_PROGRESS_THROTTLE_MS: number = 100;
const BALL_CLICK_DEBOUNCE_MS: number = 300;
const SUSPEND_DELAY_REASON: string = 'FloatQuestionSolve';

const BALL_COLOR_IDLE_BG: string = '#176B61';
const BALL_COLOR_IDLE_TITLE: string = '#FFFFFF';
const BALL_COLOR_IDLE_CONTENT: string = '#D9F3EE';

const BALL_COLOR_BUSY_BG: string = '#B86B1A';
const BALL_COLOR_BUSY_TITLE: string = '#FFFFFF';
const BALL_COLOR_BUSY_CONTENT: string = '#FFF2DF';

const BALL_COLOR_ERROR_BG: string = '#B43C3C';
const BALL_COLOR_ERROR_TITLE: string = '#FFFFFF';
const BALL_COLOR_ERROR_CONTENT: string = '#FFE4E4';

const DEFAULT_FLOATING_STATUS: string = '闪控球未开启。开启后可在其他应用点球静默截题。';
const MISSING_KEY_STATUS_MESSAGE: string = '尚未配置 DeepSeek API Key，请先在首页设置后点重搜。';
const STREAMING_STATUS_MESSAGE: string = 'DeepSeek 正在流式输出…';

interface ScreenCaptureOutcome {
  pixelMap?: image.PixelMap;
  width?: number;
  height?: number;
  errorMessage?: string;
}

interface RecordPatch {
  status?: QuestionRecordStatus;
  statusMessage?: string;
  imageWidth?: number;
  imageHeight?: number;
  screenshot?: image.PixelMap;
  cropRect?: CropRect;
  clearCropRect?: boolean;
  answer?: SolvedAnswer;
  clearAnswer?: boolean;
  modelName?: string;
  elapsedMs?: number;
  clearElapsedMs?: boolean;
}

function padTwoDigits(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

export function formatRecordTime(timestamp: number): string {
  const date = new Date(timestamp);
  const hours = padTwoDigits(date.getHours());
  const minutes = padTwoDigits(date.getMinutes());
  const seconds = padTwoDigits(date.getSeconds());
  return `${hours}:${minutes}:${seconds}`;
}

export function createSampleRecord(): QuestionRecord {
  const answer: SolvedAnswer = {
    shortAnswer: '收敛，极限为 0',
    answer: '收敛，极限为 0。',
    questionText: '数列 aₙ = 1 / 2ⁿ 收敛吗？极限是多少？',
    analysis: 'aₙ = (1/2)ⁿ。底数在 0 和 1 之间，每一项都是前一项的一半，因此 n 趋于无穷时，aₙ 趋于 0。当前为内置例题，配置 DeepSeek API Key 后即可直接截屏识题。'
  };
  return {
    id: 'sample-record',
    sequence: 0,
    createdAt: Date.now(),
    source: 'sample',
    status: 'done',
    statusMessage: '内置例题 · 本地静态演示',
    modelName: '内置例题',
    answer
  };
}

export async function requestPermission(
  context: common.UIAbilityContext,
  permission: Permissions
): Promise<boolean> {
  try {
    const manager = abilityAccessCtrl.createAtManager();
    const bundle = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
    );
    const status = await manager.checkAccessToken(bundle.appInfo.accessTokenId, permission);
    if (status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
      return true;
    }
    const result = await manager.requestPermissionsFromUser(context, [permission]);
    return result.authResults.length > 0 &&
      result.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  } catch (_error) {
    return false;
  }
}

function getCodePointUtf8Bytes(codePoint: number): number {
  if (codePoint <= 0x7F) {
    return 1;
  }
  if (codePoint <= 0x7FF) {
    return 2;
  }
  if (codePoint <= 0xFFFF) {
    return 3;
  }
  return 4;
}

function getUtf8ByteLength(text: string): number {
  let bytes: number = 0;
  let index: number = 0;
  while (index < text.length) {
    const codeUnit = text.charCodeAt(index);
    if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF && index + 1 < text.length) {
      const low = text.charCodeAt(index + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        bytes += 4;
        index += 2;
        continue;
      }
    }
    bytes += getCodePointUtf8Bytes(codeUnit);
    index += 1;
  }
  return bytes;
}

function truncateUtf8Bytes(text: string, maxBytes: number, ellipsis: string = '…'): string {
  if (maxBytes <= 0 || text.length === 0) {
    return '';
  }
  if (getUtf8ByteLength(text) <= maxBytes) {
    return text;
  }

  const ellipsisBytes = getUtf8ByteLength(ellipsis);
  const useEllipsis = ellipsis.length > 0 && ellipsisBytes < maxBytes;
  const budget = useEllipsis ? maxBytes - ellipsisBytes : maxBytes;

  let usedBytes: number = 0;
  let endIndex: number = 0;
  while (endIndex < text.length) {
    const codeUnit = text.charCodeAt(endIndex);
    let step: number = 1;
    let charBytes: number = getCodePointUtf8Bytes(codeUnit);
    if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF && endIndex + 1 < text.length) {
      const low = text.charCodeAt(endIndex + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        step = 2;
        charBytes = 4;
      }
    }
    if (usedBytes + charBytes > budget) {
      break;
    }
    usedBytes += charBytes;
    endIndex += step;
  }

  const prefix = text.slice(0, endIndex);
  return useEllipsis ? `${prefix}${ellipsis}` : prefix;
}

function buildBallParams(
  title: string,
  content: string,
  backgroundColor?: string,
  titleColor?: string,
  contentColor?: string
): floatingBall.FloatingBallParams {
  const truncatedTitle = truncateUtf8Bytes(title.trim(), MAX_FLOATING_BALL_BYTES);
  const safeTitle = truncatedTitle.length > 0 ? truncatedTitle : '搜题';
  const safeContent = truncateUtf8Bytes(content.trim(), MAX_FLOATING_BALL_BYTES);

  const params: floatingBall.FloatingBallParams = {
    template: floatingBall.FloatingBallTemplate.NORMAL,
    title: safeTitle,
    content: safeContent
  };
  if (backgroundColor !== undefined && backgroundColor.length > 0) {
    params.backgroundColor = backgroundColor;
    if (titleColor !== undefined && titleColor.length > 0) {
      params.titleColor = titleColor;
    }
    if (contentColor !== undefined && contentColor.length > 0) {
      params.contentColor = contentColor;
    }
  }
  return params;
}

function schedulePixelMapRelease(pixelMap?: image.PixelMap): void {
  if (pixelMap === undefined) {
    return;
  }
  setTimeout(() => {
    try {
      pixelMap.release().catch(() => {
        // Ignore already released PixelMap errors.
      });
    } catch (_error) {
      // Ignore synchronous release failures.
    }
  }, PIXEL_MAP_RELEASE_DELAY_MS);
}

function clampUnit(value: number): number {
  if (!Number.isFinite(value) || value < 0) {
    return 0;
  }
  if (value > 1) {
    return 1;
  }
  return value;
}

function normalizeCropRect(cropRect?: CropRect): CropRect | undefined {
  if (cropRect === undefined) {
    return undefined;
  }
  if (
    !Number.isFinite(cropRect.left) ||
    !Number.isFinite(cropRect.top) ||
    !Number.isFinite(cropRect.width) ||
    !Number.isFinite(cropRect.height)
  ) {
    return undefined;
  }
  const left = clampUnit(cropRect.left);
  const top = clampUnit(cropRect.top);
  const right = clampUnit(cropRect.left + cropRect.width);
  const bottom = clampUnit(cropRect.top + cropRect.height);
  const width = Math.max(0, right - left);
  const height = Math.max(0, bottom - top);
  if (width <= 0 || height <= 0) {
    return undefined;
  }
  if (left <= 0.005 && top <= 0.005 && width >= 0.99 && height >= 0.99) {
    return undefined;
  }
  return {
    left,
    top,
    width,
    height
  };
}

function hasAnyAnswerContent(answer: SolvedAnswer): boolean {
  return answer.shortAnswer.length > 0 ||
    answer.answer.length > 0 ||
    answer.questionText.length > 0 ||
    answer.analysis.length > 0 ||
    (answer.reasoning !== undefined && answer.reasoning.length > 0);
}

function hasAnswerTextOutput(answer?: SolvedAnswer): boolean {
  if (answer === undefined) {
    return false;
  }
  return answer.shortAnswer.length > 0 ||
    answer.answer.length > 0 ||
    answer.questionText.length > 0 ||
    answer.analysis.length > 0;
}

function applyRecordPatch(record: QuestionRecord, patch: RecordPatch): QuestionRecord {
  const nextCropRect: CropRect | undefined = patch.clearCropRect
    ? undefined
    : (patch.cropRect !== undefined ? patch.cropRect : record.cropRect);
  const nextAnswer: SolvedAnswer | undefined = patch.clearAnswer
    ? undefined
    : (patch.answer !== undefined ? patch.answer : record.answer);
  const nextElapsedMs: number | undefined = patch.clearElapsedMs
    ? undefined
    : (patch.elapsedMs !== undefined ? patch.elapsedMs : record.elapsedMs);

  return {
    id: record.id,
    sequence: record.sequence,
    createdAt: record.createdAt,
    source: record.source,
    status: patch.status !== undefined ? patch.status : record.status,
    statusMessage: patch.statusMessage !== undefined ? patch.statusMessage : record.statusMessage,
    imageWidth: patch.imageWidth !== undefined ? patch.imageWidth : record.imageWidth,
    imageHeight: patch.imageHeight !== undefined ? patch.imageHeight : record.imageHeight,
    screenshot: patch.screenshot !== undefined ? patch.screenshot : record.screenshot,
    cropRect: nextCropRect,
    answer: nextAnswer,
    modelName: patch.modelName !== undefined ? patch.modelName : record.modelName,
    elapsedMs: nextElapsedMs
  };
}

function formatResolutionText(width?: number, height?: number): string {
  if (width !== undefined && height !== undefined) {
    return `${width} × ${height}`;
  }
  return '';
}

class SuspendDelayGuard {
  private requestId?: number;
  private refCount: number = 0;

  acquireRef(reason: string): void {
    this.refCount += 1;
    if (this.requestId !== undefined) {
      return;
    }

    let registeredId: number | undefined = undefined;
    let expiredSynchronously: boolean = false;
    try {
      const info = backgroundTaskManager.requestSuspendDelay(reason, () => {
        if (registeredId === undefined) {
          expiredSynchronously = true;
          return;
        }
        if (this.requestId === registeredId) {
          this.requestId = undefined;
        }
        this.cancelById(registeredId);
      });
      registeredId = info.requestId;
      if (expiredSynchronously || this.refCount <= 0) {
        this.requestId = undefined;
        this.cancelById(registeredId);
      } else {
        this.requestId = registeredId;
      }
    } catch (_error) {
      // When the app is in foreground or quota is unavailable, requesting transient delay may throw.
      this.requestId = undefined;
    }
  }

  releaseRef(): void {
    if (this.refCount <= 0) {
      this.refCount = 0;
      return;
    }
    this.refCount -= 1;
    if (this.refCount === 0) {
      const id = this.requestId;
      this.requestId = undefined;
      if (id !== undefined) {
        this.cancelById(id);
      }
    }
  }

  private cancelById(id: number): void {
    try {
      backgroundTaskManager.cancelSuspendDelay(id);
    } catch (_error) {
      // Ignore cancellation errors if the transient task has already expired.
    }
  }
}

async function captureScreen(ball?: floatingBall.FloatingBallController): Promise<ScreenCaptureOutcome> {
  let ballWindowId: number | undefined = undefined;
  if (ball !== undefined) {
    try {
      const windowInfo = await ball.getFloatingBallWindowInfo();
      if (Number.isInteger(windowInfo.windowId) && windowInfo.windowId > 0) {
        ballWindowId = windowInfo.windowId;
      }
    } catch (_error) {
      ballWindowId = undefined;
    }
  }

  let pixelMap: image.PixelMap | undefined = undefined;
  let lastErrorCode: number | undefined = undefined;

  if (ballWindowId !== undefined) {
    try {
      const options: screenshot.CaptureOption = {
        blackWindowIds: [ballWindowId]
      };
      pixelMap = await screenshot.capture(options);
    } catch (error) {
      lastErrorCode = (error as BusinessError).code;
      if (lastErrorCode !== 201) {
        try {
          const fallbackOptions: screenshot.CaptureOption = {};
          pixelMap = await screenshot.capture(fallbackOptions);
        } catch (fallbackError) {
          lastErrorCode = (fallbackError as BusinessError).code;
        }
      }
    }
  } else {
    try {
      const plainOptions: screenshot.CaptureOption = {};
      pixelMap = await screenshot.capture(plainOptions);
    } catch (error) {
      lastErrorCode = (error as BusinessError).code;
    }
  }

  if (pixelMap === undefined) {
    const codeText = lastErrorCode !== undefined ? `${lastErrorCode}` : '未知错误';
    return {
      errorMessage: `截屏失败（${codeText}），请检查截屏授权或当前页面的防截屏限制。`
    };
  }

  let width: number | undefined = undefined;
  let height: number | undefined = undefined;
  try {
    const info = await pixelMap.getImageInfo();
    width = info.size.width;
    height = info.size.height;
  } catch (_error) {
    // Resolution metadata is optional; keep the captured PixelMap.
  }

  return {
    pixelMap,
    width,
    height
  };
}

export class FloatingSearch {
  private ball?: floatingBall.FloatingBallController;
  private clickHandler?: Callback<void>;
  private stateChangeHandler?: Callback<floatingBall.FloatingBallState>;
  private ballSessionToken: number = 0;
  private isStarting: boolean = false;
  private isBallCapturing: boolean = false;
  private activeSolveCount: number = 0;
  private activeBallSolveCount: number = 0;
  private ballUpdateSeq: number = 0;
  private ballUpdateChain: Promise<void> = Promise.resolve();
  private isBallShowingIdle: boolean = false;
  private lastBallRecordId?: string;
  private lastBallClickAt: number = 0;
  private nextSequence: number = 0;
  private recordUidCounter: number = 0;
  private solveTokenCounter: number = 0;
  private recordSolveSignals: Map<string, SolveCancelSignal> = new Map<string, SolveCancelSignal>();
  private recordSolveTokens: Map<string, number> = new Map<string, number>();

  private cachedApiKey: string = '';
  private apiKeyLoaded: boolean = false;
  private apiKeyMutationSeq: number = 0;
  private cachedThinkingEnabled: boolean = false;
  private thinkingLoaded: boolean = false;
  private thinkingMutationSeq: number = 0;
  private cachedWebSearchEnabled: boolean = true;
  private webSearchLoaded: boolean = false;
  private webSearchWriteVersion: number = 0;
  private settingsContext?: common.Context;
  private settingsLoadPromise?: Promise<void>;

  private solver: QuestionSolver;
  private readonly suspendDelayGuard: SuspendDelayGuard = new SuspendDelayGuard();

  constructor() {
    this.solver = new DeepSeekSolver(async (): Promise<DeepSeekRuntimeConfig> => {
      return await this.getDeepSeekConfig();
    });
    this.ensureAppStorageInitialized();
  }

  setSolver(solver: QuestionSolver): void {
    this.solver = solver;
  }

  async initSettings(context: common.Context): Promise<void> {
    this.ensureAppStorageInitialized();
    this.settingsContext = context;

    if (this.apiKeyLoaded && this.thinkingLoaded && this.webSearchLoaded) {
      this.syncApiKeyStorage();
      this.syncThinkingStorage();
      this.syncWebSearchStorage();
      return;
    }

    if (this.settingsLoadPromise !== undefined) {
      await this.settingsLoadPromise;
      if (this.apiKeyLoaded && this.thinkingLoaded && this.webSearchLoaded) {
        this.syncApiKeyStorage();
        this.syncThinkingStorage();
        this.syncWebSearchStorage();
        return;
      }
    }

    const loadTask = this.loadSettingsInternal(context);
    this.settingsLoadPromise = loadTask;
    try {
      await loadTask;
    } finally {
      if (this.settingsLoadPromise === loadTask) {
        this.settingsLoadPromise = undefined;
      }
    }
  }

  async saveApiKey(rawKey: string): Promise<string> {
    this.ensureAppStorageInitialized();
    const trimmed = rawKey.trim();
    if (trimmed.length === 0) {
      return '请先输入 DeepSeek API Key。';
    }
    if (/[\r\n]/.test(trimmed)) {
      throw new Error('API Key 格式无效，请勿包含换行符。');
    }

    const mutationSeq = ++this.apiKeyMutationSeq;
    try {
      await saveStoredApiKey(trimmed);
    } catch (error) {
      const rawMessage = error instanceof Error ? error.message : '';
      throw new Error(this.sanitizeDisplayMessage(rawMessage, '保存 DeepSeek API Key 失败，请稍后重试。', trimmed));
    }

    if (mutationSeq === this.apiKeyMutationSeq) {
      this.cachedApiKey = trimmed;
      this.apiKeyLoaded = true;
      this.syncApiKeyStorage();
    }
    return `已安全保存 DeepSeek API Key（${maskApiKey(trimmed)}）。`;
  }

  async clearApiKey(): Promise<string> {
    this.ensureAppStorageInitialized();
    const mutationSeq = ++this.apiKeyMutationSeq;
    try {
      await clearStoredApiKey();
    } catch (error) {
      const rawMessage = error instanceof Error ? error.message : '';
      throw new Error(this.sanitizeDisplayMessage(rawMessage, '清除 DeepSeek API Key 失败，请稍后重试。'));
    }

    if (mutationSeq === this.apiKeyMutationSeq) {
      this.cachedApiKey = '';
      this.apiKeyLoaded = true;
      this.syncApiKeyStorage();
    }
    return '已清除已保存的 DeepSeek API Key。';
  }

  async setThinkingEnabled(context: common.Context, enabled: boolean): Promise<void> {
    this.ensureAppStorageInitialized();
    this.settingsContext = context;
    const mutationSeq = ++this.thinkingMutationSeq;
    try {
      await saveThinkingEnabled(context, enabled);
      if (mutationSeq === this.thinkingMutationSeq) {
        this.cachedThinkingEnabled = enabled;
        this.thinkingLoaded = true;
        this.syncThinkingStorage();
      }
    } catch (_error) {
      if (mutationSeq === this.thinkingMutationSeq) {
        this.syncThinkingStorage();
      }
      throw new Error('保存思考模式设置失败，请稍后重试。');
    }
  }

  async setWebSearchEnabled(context: common.Context, enabled: boolean): Promise<void> {
    this.ensureAppStorageInitialized();
    this.settingsContext = context;
    const writeVersion = ++this.webSearchWriteVersion;
    try {
      await saveWebSearchEnabled(context, enabled);
      if (writeVersion === this.webSearchWriteVersion) {
        this.cachedWebSearchEnabled = enabled;
        this.webSearchLoaded = true;
        this.syncWebSearchStorage();
      }
    } catch (_error) {
      if (writeVersion === this.webSearchWriteVersion) {
        this.syncWebSearchStorage();
      }
      throw new Error('保存联网搜索设置失败，请稍后重试。');
    }
  }

  async testApiKey(candidateKey?: string): Promise<ConnectionTestResult> {
    this.ensureAppStorageInitialized();
    const trimmedCandidate = candidateKey !== undefined ? candidateKey.trim() : '';
    const keyToTest = trimmedCandidate.length > 0 ? trimmedCandidate : await this.resolveApiKey();
    if (keyToTest.length === 0) {
      return {
        ok: false,
        message: '请先输入 DeepSeek API Key。'
      };
    }
    if (/[\r\n]/.test(keyToTest)) {
      return {
        ok: false,
        message: 'API Key 格式无效，请勿包含换行符。'
      };
    }
    return await testDeepSeekConnection(keyToTest);
  }

  async start(context: common.UIAbilityContext): Promise<string> {
    this.ensureAppStorageInitialized();
    this.settingsContext = context;
    if (!this.apiKeyLoaded || !this.thinkingLoaded || !this.webSearchLoaded) {
      void this.initSettings(context);
    }

    if (this.ball !== undefined) {
      const activeMessage = '闪控球已开启。切到题目页面后点球静默截题，结果保存在下方列表。';
      this.setBallState(true, activeMessage);
      return activeMessage;
    }
    if (this.isStarting) {
      return '闪控球正在开启中，请稍候。';
    }

    this.isStarting = true;
    const startToken = ++this.ballSessionToken;
    this.activeBallSolveCount = 0;
    this.ballUpdateSeq += 1;
    this.lastBallClickAt = 0;

    try {
      let enabled: boolean = false;
      try {
        enabled = floatingBall.isFloatingBallEnabled();
      } catch (_error) {
        enabled = false;
      }
      if (!enabled) {
        const message = '当前设备未开放闪控球能力。';
        this.setBallState(false, message);
        return message;
      }

      const hasBallPermission = await this.checkBallPermission();
      if (startToken !== this.ballSessionToken) {
        return '闪控球已取消开启。';
      }
      if (!hasBallPermission) {
        const message = '跨应用闪控球需要 USE_FLOAT_BALL 权限，请检查签名配置。当前仍可使用截屏试拍。';
        this.setBallState(false, message);
        return message;
      }

      const hasCapturePermission = await requestPermission(context, CAPTURE_PERMISSION);
      if (startToken !== this.ballSessionToken) {
        return '闪控球已取消开启。';
      }
      if (!hasCapturePermission) {
        const message = '请允许截屏权限后再开启闪控球。';
        this.setBallState(false, message);
        return message;
      }

      const ball = await floatingBall.create({ context });
      if (startToken !== this.ballSessionToken) {
        return '闪控球已取消开启。';
      }

      const clickHandler: Callback<void> = () => {
        this.onBallClick(startToken);
      };
      const stateChangeHandler: Callback<floatingBall.FloatingBallState> =
        (state: floatingBall.FloatingBallState) => {
          this.onBallStateChange(startToken, state);
        };

      try {
        ball.on('click', clickHandler);
        ball.on('stateChange', stateChangeHandler);
        this.ball = ball;
        this.clickHandler = clickHandler;
        this.stateChangeHandler = stateChangeHandler;

        await ball.startFloatingBall(this.buildIdleBallParams());
        if (startToken !== this.ballSessionToken) {
          this.detachBallListeners(ball, clickHandler, stateChangeHandler);
          try {
            await ball.stopFloatingBall();
          } catch (_stopError) {
            // Ignore errors while cancelling an aborted start.
          }
          return '闪控球已关闭，历史搜题记录已保留。';
        }

        const successMessage = '闪控球已开启。切到题目页面后点球静默截题，结果保存在下方列表。';
        this.isBallShowingIdle = true;
        this.lastBallRecordId = undefined;
        this.setBallState(true, successMessage);
        return successMessage;
      } catch (error) {
        this.detachBallListeners(ball, clickHandler, stateChangeHandler);
        if (this.ball === ball) {
          this.ball = undefined;
          this.clickHandler = undefined;
          this.stateChangeHandler = undefined;
        }
        if (startToken !== this.ballSessionToken) {
          return '闪控球已取消开启。';
        }
        const code = (error as BusinessError).code;
        const message = `无法开启闪控球（${code ?? '未知错误'}）。`;
        this.setBallState(false, message);
        return message;
      }
    } catch (error) {
      if (startToken !== this.ballSessionToken) {
        return '闪控球已取消开启。';
      }
      const code = (error as BusinessError).code;
      const message = `无法开启闪控球（${code ?? '未知错误'}）。`;
      this.setBallState(false, message);
      return message;
    } finally {
      this.isStarting = false;
    }
  }

  async stop(): Promise<void> {
    this.ensureAppStorageInitialized();
    const currentBall = this.ball;
    const currentClickHandler = this.clickHandler;
    const currentStateHandler = this.stateChangeHandler;

    this.ballSessionToken++;
    this.activeBallSolveCount = 0;
    this.ballUpdateSeq += 1;
    this.lastBallClickAt = 0;
    this.ball = undefined;
    this.clickHandler = undefined;
    this.stateChangeHandler = undefined;
    this.isBallShowingIdle = false;
    this.lastBallRecordId = undefined;
    this.setBallState(false, '闪控球已关闭，历史搜题记录已保留。');

    if (currentBall === undefined) {
      return;
    }
    this.detachBallListeners(currentBall, currentClickHandler, currentStateHandler);
    try {
      await currentBall.stopFloatingBall();
    } catch (_error) {
      // Ignore errors when the floating ball was already closed by the system.
    }
  }

  async captureTrial(context: common.UIAbilityContext): Promise<QuestionRecord> {
    this.ensureAppStorageInitialized();
    this.settingsContext = context;

    const granted = await requestPermission(context, CAPTURE_PERMISSION);
    if (!granted) {
      const sequence = ++this.nextSequence;
      const deniedRecord = this.createRecord(
        sequence,
        'trial',
        'error',
        '未获得截屏权限，请在系统弹窗中允许截屏后重试。'
      );
      this.prependRecord(deniedRecord);
      return deniedRecord;
    }

    const sequence = ++this.nextSequence;
    const initialRecord = this.createRecord(sequence, 'trial', 'capturing', '正在截取当前屏幕…');
    this.prependRecord(initialRecord);

    const outcome = await captureScreen(this.ball);
    if (outcome.pixelMap === undefined) {
      const errorMessage = outcome.errorMessage ?? '截屏失败，请稍后重试。';
      const failedRecord = this.updateRecord(initialRecord.id, {
        status: 'error',
        statusMessage: errorMessage
      });
      return failedRecord ?? applyRecordPatch(initialRecord, {
        status: 'error',
        statusMessage: errorMessage
      });
    }

    const sizeText = formatResolutionText(outcome.width, outcome.height);
    if (await this.isActiveSolverMissingKey()) {
      const missingKeyRecord = this.updateRecord(initialRecord.id, {
        status: 'error',
        statusMessage: MISSING_KEY_STATUS_MESSAGE,
        imageWidth: outcome.width,
        imageHeight: outcome.height,
        screenshot: outcome.pixelMap,
        modelName: this.solver.name,
        clearAnswer: true,
        clearElapsedMs: true
      });
      if (missingKeyRecord === undefined) {
        schedulePixelMapRelease(outcome.pixelMap);
        return applyRecordPatch(initialRecord, {
          status: 'error',
          statusMessage: '记录已被删除。'
        });
      }
      return missingKeyRecord;
    }

    const solvingMessage = sizeText.length > 0 ? `已截屏 · ${sizeText}，正在识题…` : '已截屏，正在识题…';
    const solvingRecord = this.updateRecord(initialRecord.id, {
      status: 'solving',
      statusMessage: solvingMessage,
      imageWidth: outcome.width,
      imageHeight: outcome.height,
      screenshot: outcome.pixelMap,
      modelName: this.solver.name
    });
    if (solvingRecord === undefined) {
      // The record was deleted before the screenshot attached; release immediately.
      schedulePixelMapRelease(outcome.pixelMap);
      return applyRecordPatch(initialRecord, {
        status: 'error',
        statusMessage: '记录已被删除。'
      });
    }

    void this.runBackgroundSolve(initialRecord.id, sequence, outcome.pixelMap, sizeText);
    return solvingRecord;
  }

  async retryRecord(id: string, cropRect?: CropRect, useFullImage: boolean = false): Promise<void> {
    this.ensureAppStorageInitialized();
    const record = this.findRecord(id);
    if (record === undefined || record.screenshot === undefined) {
      return;
    }

    const screenshot = record.screenshot;
    const sizeText = formatResolutionText(record.imageWidth, record.imageHeight);
    let effectiveCropRect: CropRect | undefined = undefined;
    if (!useFullImage) {
      effectiveCropRect = cropRect !== undefined
        ? normalizeCropRect(cropRect)
        : normalizeCropRect(record.cropRect);
    }

    const updated = this.updateRecord(id, {
      status: 'solving',
      statusMessage: '正在重新发送给 DeepSeek…',
      cropRect: effectiveCropRect,
      clearCropRect: effectiveCropRect === undefined,
      clearAnswer: true,
      clearElapsedMs: true,
      modelName: this.solver.name
    });
    if (updated === undefined) {
      return;
    }

    void this.runBackgroundSolve(id, updated.sequence, screenshot, sizeText, undefined, effectiveCropRect);
  }

  deleteRecord(id: string): void {
    this.ensureAppStorageInitialized();
    const current = this.getRecords();
    const next: QuestionRecord[] = [];
    const removed: QuestionRecord[] = [];

    for (let index = 0; index < current.length; index++) {
      const item = current[index];
      if (item.id === id) {
        removed.push(item);
      } else {
        next.push(item);
      }
    }

    if (removed.length === 0) {
      return;
    }

    this.cancelRecordSolve(id);
    AppStorage.setOrCreate<QuestionRecord[]>(QUESTION_RECORDS_KEY, next);
    for (let index = 0; index < removed.length; index++) {
      schedulePixelMapRelease(removed[index].screenshot);
    }

    if (
      this.ball !== undefined &&
      !this.isBallCapturing &&
      this.activeSolveCount === 0 &&
      (next.length === 0 || this.isBallShowingIdle || this.lastBallRecordId === id)
    ) {
      this.isBallShowingIdle = true;
      this.lastBallRecordId = undefined;
      void this.queueBallUpdate(this.ballSessionToken, this.buildIdleBallParams(next.length));
    }
  }

  clearRecords(): void {
    this.ensureAppStorageInitialized();
    const current = this.getRecords();
    this.cancelAllRecordSolves();
    AppStorage.setOrCreate<QuestionRecord[]>(QUESTION_RECORDS_KEY, []);

    for (let index = 0; index < current.length; index++) {
      schedulePixelMapRelease(current[index].screenshot);
    }

    if (!this.isBallCapturing && this.activeSolveCount === 0) {
      this.nextSequence = 0;
      if (this.ball !== undefined) {
        this.isBallShowingIdle = true;
        this.lastBallRecordId = undefined;
        void this.queueBallUpdate(this.ballSessionToken, this.buildIdleBallParams(0));
      }
    }
  }

  private ensureAppStorageInitialized(): void {
    if (AppStorage.get<QuestionRecord[]>(QUESTION_RECORDS_KEY) === undefined) {
      AppStorage.setOrCreate<QuestionRecord[]>(QUESTION_RECORDS_KEY, []);
    }
    if (AppStorage.get<boolean>(FLOATING_ENABLED_KEY) === undefined) {
      AppStorage.setOrCreate<boolean>(FLOATING_ENABLED_KEY, false);
    }
    if (AppStorage.get<string>(FLOATING_STATUS_KEY) === undefined) {
      AppStorage.setOrCreate<string>(FLOATING_STATUS_KEY, DEFAULT_FLOATING_STATUS);
    }
    if (AppStorage.get<boolean>(API_KEY_CONFIGURED_KEY) === undefined) {
      AppStorage.setOrCreate<boolean>(API_KEY_CONFIGURED_KEY, false);
    }
    if (AppStorage.get<string>(API_KEY_MASKED_KEY) === undefined) {
      AppStorage.setOrCreate<string>(API_KEY_MASKED_KEY, '');
    }
    if (AppStorage.get<boolean>(THINKING_ENABLED_KEY) === undefined) {
      AppStorage.setOrCreate<boolean>(THINKING_ENABLED_KEY, false);
    }
    if (AppStorage.get<boolean>(WEB_SEARCH_ENABLED_KEY) === undefined) {
      AppStorage.setOrCreate<boolean>(WEB_SEARCH_ENABLED_KEY, true);
    }
  }

  private syncApiKeyStorage(): void {
    const configured = this.cachedApiKey.length > 0;
    AppStorage.setOrCreate<boolean>(API_KEY_CONFIGURED_KEY, configured);
    AppStorage.setOrCreate<string>(API_KEY_MASKED_KEY, configured ? maskApiKey(this.cachedApiKey) : '');
  }

  private syncThinkingStorage(): void {
    AppStorage.setOrCreate<boolean>(THINKING_ENABLED_KEY, this.cachedThinkingEnabled);
  }

  private syncWebSearchStorage(): void {
    AppStorage.setOrCreate<boolean>(WEB_SEARCH_ENABLED_KEY, this.cachedWebSearchEnabled);
  }

  private async loadSettingsInternal(context: common.Context): Promise<void> {
    if (!this.apiKeyLoaded) {
      const keySeqBefore = this.apiKeyMutationSeq;
      try {
        const storedKey = (await loadStoredApiKey()).trim();
        if (keySeqBefore === this.apiKeyMutationSeq) {
          this.cachedApiKey = storedKey;
          this.apiKeyLoaded = true;
          this.syncApiKeyStorage();
        }
      } catch (_error) {
        if (keySeqBefore === this.apiKeyMutationSeq) {
          this.syncApiKeyStorage();
        }
      }
    } else {
      this.syncApiKeyStorage();
    }

    if (!this.thinkingLoaded) {
      await this.loadThinkingFromStore(context);
    } else {
      this.syncThinkingStorage();
    }

    if (!this.webSearchLoaded) {
      await this.loadWebSearchFromStore(context);
    } else {
      this.syncWebSearchStorage();
    }
  }

  private async loadThinkingFromStore(context: common.Context): Promise<void> {
    const thinkingSeqBefore = this.thinkingMutationSeq;
    try {
      const enabled = await loadThinkingEnabled(context);
      if (thinkingSeqBefore === this.thinkingMutationSeq) {
        this.cachedThinkingEnabled = enabled;
        this.thinkingLoaded = true;
        this.syncThinkingStorage();
      }
    } catch (_error) {
      if (thinkingSeqBefore === this.thinkingMutationSeq) {
        this.syncThinkingStorage();
      }
    }
  }

  private async loadWebSearchFromStore(context: common.Context): Promise<void> {
    const webSearchVersionBefore = this.webSearchWriteVersion;
    try {
      const enabled = await loadWebSearchEnabled(context);
      if (webSearchVersionBefore === this.webSearchWriteVersion) {
        this.cachedWebSearchEnabled = enabled;
        this.webSearchLoaded = true;
        this.syncWebSearchStorage();
      }
    } catch (_error) {
      if (webSearchVersionBefore === this.webSearchWriteVersion) {
        this.syncWebSearchStorage();
      }
    }
  }

  private async resolveApiKey(): Promise<string> {
    if (this.cachedApiKey.length > 0) {
      return this.cachedApiKey;
    }
    if (this.apiKeyLoaded) {
      return '';
    }
    const keySeqBefore = this.apiKeyMutationSeq;
    try {
      const storedKey = (await loadStoredApiKey()).trim();
      if (keySeqBefore === this.apiKeyMutationSeq) {
        this.cachedApiKey = storedKey;
        this.apiKeyLoaded = true;
        this.syncApiKeyStorage();
        return storedKey;
      }
      return this.cachedApiKey;
    } catch (_error) {
      return this.cachedApiKey;
    }
  }

  private async getDeepSeekConfig(): Promise<DeepSeekRuntimeConfig> {
    const apiKey = await this.resolveApiKey();
    if (!this.thinkingLoaded && this.settingsContext !== undefined) {
      await this.loadThinkingFromStore(this.settingsContext);
    }
    if (!this.webSearchLoaded && this.settingsContext !== undefined) {
      await this.loadWebSearchFromStore(this.settingsContext);
    }
    return {
      apiKey,
      thinkingEnabled: this.cachedThinkingEnabled,
      webSearchEnabled: this.cachedWebSearchEnabled
    };
  }

  private async isActiveSolverMissingKey(): Promise<boolean> {
    if (!(this.solver instanceof DeepSeekSolver)) {
      return false;
    }
    const apiKey = await this.resolveApiKey();
    return apiKey.length === 0;
  }

  private sanitizeDisplayMessage(rawText: string, fallback: string, extraSecret: string = ''): string {
    let cleaned = rawText.replace(/\r?\n/g, ' ').trim();
    if (cleaned.length === 0) {
      return fallback;
    }
    if (this.cachedApiKey.length > 0) {
      cleaned = cleaned.split(this.cachedApiKey).join('[REDACTED]');
    }
    if (extraSecret.length > 0) {
      cleaned = cleaned.split(extraSecret).join('[REDACTED]');
    }
    cleaned = cleaned.replace(/sk-[A-Za-z0-9_-]{6,}/g, '[REDACTED]');
    if (cleaned.length > 160) {
      cleaned = `${cleaned.slice(0, 157)}...`;
    }
    return cleaned.length > 0 ? cleaned : fallback;
  }

  private cancelRecordSolve(recordId: string): void {
    const existingSignal = this.recordSolveSignals.get(recordId);
    this.recordSolveSignals.delete(recordId);
    this.recordSolveTokens.delete(recordId);
    if (existingSignal !== undefined) {
      existingSignal.cancel();
    }
  }

  private cancelAllRecordSolves(): void {
    const signals: Array<SolveCancelSignal> = [];
    this.recordSolveSignals.forEach((signal: SolveCancelSignal) => {
      signals.push(signal);
    });
    this.recordSolveSignals.clear();
    this.recordSolveTokens.clear();
    for (let index = 0; index < signals.length; index++) {
      signals[index].cancel();
    }
  }

  private isCurrentSolve(recordId: string, solveToken: number): boolean {
    return this.recordSolveTokens.get(recordId) === solveToken && this.hasRecord(recordId);
  }

  private async checkBallPermission(): Promise<boolean> {
    try {
      const manager = abilityAccessCtrl.createAtManager();
      const bundle = await bundleManager.getBundleInfoForSelf(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
      );
      const status = await manager.checkAccessToken(bundle.appInfo.accessTokenId, BALL_PERMISSION);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (_error) {
      return false;
    }
  }

  private getRecords(): QuestionRecord[] {
    return AppStorage.get<QuestionRecord[]>(QUESTION_RECORDS_KEY) ?? [];
  }

  private findRecord(id: string): QuestionRecord | undefined {
    const current = this.getRecords();
    for (let index = 0; index < current.length; index++) {
      if (current[index].id === id) {
        return current[index];
      }
    }
    return undefined;
  }

  private hasRecord(id: string): boolean {
    return this.findRecord(id) !== undefined;
  }

  private setBallState(enabled: boolean, statusText: string): void {
    AppStorage.setOrCreate<boolean>(FLOATING_ENABLED_KEY, enabled);
    AppStorage.setOrCreate<string>(FLOATING_STATUS_KEY, statusText);
  }

  private setStatusText(statusText: string): void {
    AppStorage.setOrCreate<string>(FLOATING_STATUS_KEY, statusText);
  }

  private createRecord(
    sequence: number,
    source: 'ball' | 'trial' | 'sample',
    status: QuestionRecordStatus,
    statusMessage: string
  ): QuestionRecord {
    const createdAt = Date.now();
    const uid = ++this.recordUidCounter;
    return {
      id: `${source}-${uid}-${createdAt}`,
      sequence,
      createdAt,
      source,
      status,
      statusMessage
    };
  }

  private prependRecord(record: QuestionRecord): void {
    const current = this.getRecords();
    const next: QuestionRecord[] = [record];
    const evicted: QuestionRecord[] = [];

    for (let index = 0; index < current.length; index++) {
      if (next.length < MAX_RECORDS) {
        next.push(current[index]);
      } else {
        evicted.push(current[index]);
      }
    }

    AppStorage.setOrCreate<QuestionRecord[]>(QUESTION_RECORDS_KEY, next);
    for (let index = 0; index < evicted.length; index++) {
      this.cancelRecordSolve(evicted[index].id);
      schedulePixelMapRelease(evicted[index].screenshot);
    }
  }

  private updateRecord(id: string, patch: RecordPatch): QuestionRecord | undefined {
    const current = this.getRecords();
    const next: QuestionRecord[] = [];
    let updated: QuestionRecord | undefined = undefined;
    let replacedPixelMap: image.PixelMap | undefined = undefined;

    for (let index = 0; index < current.length; index++) {
      const item = current[index];
      if (item.id === id) {
        if (
          patch.screenshot !== undefined &&
          item.screenshot !== undefined &&
          item.screenshot !== patch.screenshot
        ) {
          replacedPixelMap = item.screenshot;
        }
        updated = applyRecordPatch(item, patch);
        next.push(updated);
      } else {
        next.push(item);
      }
    }

    if (updated === undefined) {
      return undefined;
    }

    AppStorage.setOrCreate<QuestionRecord[]>(QUESTION_RECORDS_KEY, next);
    if (replacedPixelMap !== undefined) {
      schedulePixelMapRelease(replacedPixelMap);
    }
    return updated;
  }

  private buildIdleBallParams(recordCount?: number): floatingBall.FloatingBallParams {
    const count = recordCount !== undefined ? recordCount : this.getRecords().length;
    const content = count > 0 ? `已有${count}题` : '点此截题';
    return buildBallParams(
      '搜题',
      content,
      BALL_COLOR_IDLE_BG,
      BALL_COLOR_IDLE_TITLE,
      BALL_COLOR_IDLE_CONTENT
    );
  }

  private buildBusyBallParams(sequence: number, activeCount: number = 1): floatingBall.FloatingBallParams {
    const content = activeCount > 1 ? `${activeCount}题进行中` : `第${sequence}题`;
    return buildBallParams(
      '识题中',
      content,
      BALL_COLOR_BUSY_BG,
      BALL_COLOR_BUSY_TITLE,
      BALL_COLOR_BUSY_CONTENT
    );
  }

  private buildSearchingBallParams(sequence: number): floatingBall.FloatingBallParams {
    return buildBallParams(
      '联网中',
      `第${sequence}题`,
      BALL_COLOR_BUSY_BG,
      BALL_COLOR_BUSY_TITLE,
      BALL_COLOR_BUSY_CONTENT
    );
  }

  private buildRemainingBusyBallParams(remainingCount: number): floatingBall.FloatingBallParams {
    return buildBallParams(
      '识题中',
      `剩${remainingCount}题`,
      BALL_COLOR_BUSY_BG,
      BALL_COLOR_BUSY_TITLE,
      BALL_COLOR_BUSY_CONTENT
    );
  }

  private buildDoneBallParams(sequence: number, shortAnswer: string): floatingBall.FloatingBallParams {
    const safeAnswer = shortAnswer.trim().length > 0 ? shortAnswer : '回应用查看';
    return buildBallParams(
      `第${sequence}题完成`,
      safeAnswer,
      BALL_COLOR_IDLE_BG,
      BALL_COLOR_IDLE_TITLE,
      BALL_COLOR_IDLE_CONTENT
    );
  }

  private buildErrorBallParams(
    title: string = '截屏失败',
    content: string = '点球重试'
  ): floatingBall.FloatingBallParams {
    return buildBallParams(
      title,
      content,
      BALL_COLOR_ERROR_BG,
      BALL_COLOR_ERROR_TITLE,
      BALL_COLOR_ERROR_CONTENT
    );
  }

  private async updateBallAfterMissingKey(
    sessionToken: number,
    recordId: string,
    sequence: number,
    recordStillExists: boolean
  ): Promise<void> {
    if (sessionToken !== this.ballSessionToken) {
      return;
    }
    if (this.activeBallSolveCount > 0) {
      const remaining = this.activeBallSolveCount;
      this.isBallShowingIdle = false;
      this.lastBallRecordId = undefined;
      if (recordStillExists) {
        this.setStatusText(`第 ${sequence} 题尚未配置 DeepSeek API Key，仍有 ${remaining} 题正在识别…`);
      } else {
        this.setStatusText(`仍有 ${remaining} 题正在后台识别…`);
      }
      await this.queueBallUpdate(
        sessionToken,
        this.buildRemainingBusyBallParams(remaining)
      );
    } else if (recordStillExists) {
      this.isBallShowingIdle = false;
      this.lastBallRecordId = recordId;
      this.setStatusText(MISSING_KEY_STATUS_MESSAGE);
      await this.queueBallUpdate(
        sessionToken,
        this.buildErrorBallParams('未配Key', '回应用设置')
      );
    } else {
      this.isBallShowingIdle = true;
      this.lastBallRecordId = undefined;
      await this.queueBallUpdate(sessionToken, this.buildIdleBallParams());
    }
  }

  private detachBallListeners(
    ball?: floatingBall.FloatingBallController,
    clickHandler?: Callback<void>,
    stateChangeHandler?: Callback<floatingBall.FloatingBallState>
  ): void {
    if (ball === undefined) {
      return;
    }
    try {
      if (clickHandler !== undefined) {
        ball.off('click', clickHandler);
      } else {
        ball.off('click');
      }
    } catch (_error) {
      // Ignore unregister failures when controller is already destroyed.
    }
    try {
      if (stateChangeHandler !== undefined) {
        ball.off('stateChange', stateChangeHandler);
      } else {
        ball.off('stateChange');
      }
    } catch (_error) {
      // Ignore unregister failures when controller is already destroyed.
    }
  }

  private onBallStateChange(sessionToken: number, state: floatingBall.FloatingBallState): void {
    if (sessionToken !== this.ballSessionToken) {
      return;
    }
    if (state === floatingBall.FloatingBallState.STOPPED) {
      const currentBall = this.ball;
      const currentClickHandler = this.clickHandler;
      const currentStateHandler = this.stateChangeHandler;

      this.ballSessionToken++;
      this.activeBallSolveCount = 0;
      this.ballUpdateSeq += 1;
      this.lastBallClickAt = 0;
      this.ball = undefined;
      this.clickHandler = undefined;
      this.stateChangeHandler = undefined;
      this.isBallShowingIdle = false;
      this.lastBallRecordId = undefined;
      this.detachBallListeners(currentBall, currentClickHandler, currentStateHandler);
      this.setBallState(false, '闪控球已关闭，历史搜题记录已保留。');
    }
  }

  private onBallClick(sessionToken: number): void {
    if (sessionToken !== this.ballSessionToken || this.ball === undefined) {
      return;
    }
    const now = Date.now();
    if (this.isBallCapturing || now - this.lastBallClickAt < BALL_CLICK_DEBOUNCE_MS) {
      return;
    }
    this.lastBallClickAt = now;
    void this.handleBallCapture(sessionToken, this.ball);
  }

  private async handleBallCapture(
    sessionToken: number,
    ball: floatingBall.FloatingBallController
  ): Promise<void> {
    this.isBallCapturing = true;
    let sequence: number = 0;
    let initialRecord: QuestionRecord | undefined = undefined;
    let outcome: ScreenCaptureOutcome | undefined = undefined;

    try {
      sequence = ++this.nextSequence;
      initialRecord = this.createRecord(sequence, 'ball', 'capturing', '正在静默截取当前屏幕…');
      this.prependRecord(initialRecord);
      this.setStatusText(`正在静默截屏第 ${sequence} 题…`);

      outcome = await captureScreen(ball);
    } catch (_error) {
      outcome = {
        errorMessage: '截屏失败，请点击闪控球重试。'
      };
    } finally {
      this.isBallCapturing = false;
    }

    if (initialRecord === undefined || outcome === undefined) {
      return;
    }

    if (outcome.pixelMap === undefined) {
      const errorMessage = outcome.errorMessage ?? '截屏失败，请点击闪控球重试。';
      const failedRecord = this.updateRecord(initialRecord.id, {
        status: 'error',
        statusMessage: errorMessage
      });
      if (sessionToken === this.ballSessionToken) {
        if (failedRecord !== undefined) {
          this.isBallShowingIdle = false;
          this.lastBallRecordId = initialRecord.id;
          this.setStatusText(`第 ${sequence} 题截屏失败，可点击闪控球重试。`);
          await this.queueBallUpdate(sessionToken, this.buildErrorBallParams('截屏失败', '点球重试'));
        } else if (this.activeBallSolveCount > 0) {
          this.isBallShowingIdle = false;
          this.lastBallRecordId = undefined;
          await this.queueBallUpdate(
            sessionToken,
            this.buildRemainingBusyBallParams(this.activeBallSolveCount)
          );
        } else {
          this.isBallShowingIdle = true;
          this.lastBallRecordId = undefined;
          await this.queueBallUpdate(sessionToken, this.buildIdleBallParams());
        }
      }
      return;
    }

    const sizeText = formatResolutionText(outcome.width, outcome.height);
    if (await this.isActiveSolverMissingKey()) {
      const missingKeyAttached = this.updateRecord(initialRecord.id, {
        status: 'error',
        statusMessage: MISSING_KEY_STATUS_MESSAGE,
        imageWidth: outcome.width,
        imageHeight: outcome.height,
        screenshot: outcome.pixelMap,
        modelName: this.solver.name,
        clearAnswer: true,
        clearElapsedMs: true
      });
      if (missingKeyAttached === undefined) {
        schedulePixelMapRelease(outcome.pixelMap);
      }
      await this.updateBallAfterMissingKey(
        sessionToken,
        initialRecord.id,
        sequence,
        missingKeyAttached !== undefined
      );
      return;
    }

    const solvingMessage = sizeText.length > 0 ? `已截屏 · ${sizeText}，正在识题…` : '已截屏，正在识题…';
    const attached = this.updateRecord(initialRecord.id, {
      status: 'solving',
      statusMessage: solvingMessage,
      imageWidth: outcome.width,
      imageHeight: outcome.height,
      screenshot: outcome.pixelMap,
      modelName: this.solver.name
    });
    if (attached === undefined) {
      schedulePixelMapRelease(outcome.pixelMap);
      if (sessionToken === this.ballSessionToken) {
        if (this.activeBallSolveCount > 0) {
          this.isBallShowingIdle = false;
          this.lastBallRecordId = undefined;
          await this.queueBallUpdate(
            sessionToken,
            this.buildRemainingBusyBallParams(this.activeBallSolveCount)
          );
        } else {
          this.isBallShowingIdle = true;
          this.lastBallRecordId = undefined;
          await this.queueBallUpdate(sessionToken, this.buildIdleBallParams());
        }
      }
      return;
    }

    void this.runBackgroundSolve(initialRecord.id, sequence, outcome.pixelMap, sizeText, sessionToken);
  }

  private async runBackgroundSolve(
    recordId: string,
    sequence: number,
    pixelMap: image.PixelMap,
    sizeText: string,
    ballSessionToken?: number,
    cropRect?: CropRect
  ): Promise<void> {
    const previousSignal = this.recordSolveSignals.get(recordId);
    if (previousSignal !== undefined) {
      previousSignal.cancel();
    }
    const solveToken = ++this.solveTokenCounter;
    const signal = new SolveCancelSignal();
    this.recordSolveTokens.set(recordId, solveToken);
    this.recordSolveSignals.set(recordId, signal);

    const cleanupSolveRegistration = (): void => {
      if (this.recordSolveTokens.get(recordId) === solveToken) {
        this.recordSolveTokens.delete(recordId);
      }
      if (this.recordSolveSignals.get(recordId) === signal) {
        this.recordSolveSignals.delete(recordId);
      }
    };

    if (await this.isActiveSolverMissingKey()) {
      if (signal.isCanceled() || !this.isCurrentSolve(recordId, solveToken)) {
        cleanupSolveRegistration();
        return;
      }
      const updated = this.updateRecord(recordId, {
        status: 'error',
        statusMessage: MISSING_KEY_STATUS_MESSAGE,
        modelName: this.solver.name,
        clearAnswer: true,
        clearElapsedMs: true
      });
      cleanupSolveRegistration();
      if (ballSessionToken !== undefined && ballSessionToken === this.ballSessionToken) {
        await this.updateBallAfterMissingKey(ballSessionToken, recordId, sequence, updated !== undefined);
      } else if (ballSessionToken === undefined) {
        await this.syncIdleBallAfterTrialSolve();
      }
      return;
    }

    if (signal.isCanceled() || !this.isCurrentSolve(recordId, solveToken)) {
      cleanupSolveRegistration();
      return;
    }

    this.activeSolveCount += 1;
    this.suspendDelayGuard.acquireRef(SUSPEND_DELAY_REASON);

    const activeBallToken: number | undefined =
      ballSessionToken !== undefined && ballSessionToken === this.ballSessionToken
        ? ballSessionToken
        : undefined;
    if (activeBallToken !== undefined) {
      this.activeBallSolveCount += 1;
      const busyCount = this.activeBallSolveCount;
      this.isBallShowingIdle = false;
      this.lastBallRecordId = undefined;
      this.setStatusText(
        busyCount > 1
          ? `正在后台识别 ${busyCount} 道题目…`
          : `已截屏，正在识别第 ${sequence} 题…`
      );
      void this.queueBallUpdate(
        activeBallToken,
        this.buildBusyBallParams(sequence, busyCount)
      );
    }

    let solveCountReleased: boolean = false;
    const releaseSolveCounts = (): void => {
      if (solveCountReleased) {
        return;
      }
      solveCountReleased = true;
      this.activeSolveCount = Math.max(0, this.activeSolveCount - 1);
      if (activeBallToken !== undefined && activeBallToken === this.ballSessionToken) {
        this.activeBallSolveCount = Math.max(0, this.activeBallSolveCount - 1);
      }
    };

    const solveStartAt = Date.now();
    const activeSolver = this.solver;
    const solverName = activeSolver.name;

    let hasFlushedProgress: boolean = false;
    let lastProgressFlushAt: number = 0;
    let pendingPartial: SolvedAnswer | undefined = undefined;
    let progressTimerId: number | undefined = undefined;

    const clearProgressTimer = (): void => {
      if (progressTimerId !== undefined) {
        clearTimeout(progressTimerId);
        progressTimerId = undefined;
      }
      pendingPartial = undefined;
    };

    const flushPartial = (partial: SolvedAnswer): void => {
      if (signal.isCanceled() || !this.isCurrentSolve(recordId, solveToken)) {
        clearProgressTimer();
        return;
      }
      hasFlushedProgress = true;
      lastProgressFlushAt = Date.now();
      this.updateRecord(recordId, {
        status: 'solving',
        statusMessage: STREAMING_STATUS_MESSAGE,
        modelName: solverName,
        answer: partial
      });
    };

    const onProgress = (partial: SolvedAnswer): void => {
      if (signal.isCanceled() || !this.isCurrentSolve(recordId, solveToken)) {
        clearProgressTimer();
        return;
      }
      if (!hasAnyAnswerContent(partial)) {
        return;
      }
      const now = Date.now();
      if (!hasFlushedProgress || now - lastProgressFlushAt >= STREAM_PROGRESS_THROTTLE_MS) {
        if (progressTimerId !== undefined) {
          clearTimeout(progressTimerId);
          progressTimerId = undefined;
        }
        pendingPartial = undefined;
        flushPartial(partial);
        return;
      }
      pendingPartial = partial;
      if (progressTimerId === undefined) {
        const delay = Math.max(1, STREAM_PROGRESS_THROTTLE_MS - (now - lastProgressFlushAt));
        progressTimerId = setTimeout(() => {
          progressTimerId = undefined;
          const latestPartial = pendingPartial;
          pendingPartial = undefined;
          if (latestPartial !== undefined) {
            flushPartial(latestPartial);
          }
        }, delay);
      }
    };

    const onStatusHint = (hint: string): void => {
      if (signal.isCanceled() || !this.isCurrentSolve(recordId, solveToken)) {
        return;
      }
      const trimmedHint = hint.trim();
      if (trimmedHint.length === 0) {
        return;
      }
      const currentRecord = this.findRecord(recordId);
      if (currentRecord === undefined || currentRecord.status !== 'solving') {
        return;
      }

      const bufferedPartial = pendingPartial;
      if (bufferedPartial !== undefined) {
        clearProgressTimer();
        hasFlushedProgress = true;
        lastProgressFlushAt = Date.now();
        this.updateRecord(recordId, {
          statusMessage: trimmedHint,
          modelName: solverName,
          answer: bufferedPartial
        });
      } else {
        this.updateRecord(recordId, {
          statusMessage: trimmedHint
        });
      }

      const effectiveAnswer = bufferedPartial !== undefined ? bufferedPartial : currentRecord.answer;
      if (
        !hasAnswerTextOutput(effectiveAnswer) &&
        activeBallToken !== undefined &&
        activeBallToken === this.ballSessionToken &&
        this.activeBallSolveCount === 1 &&
        trimmedHint.includes('联网检索') &&
        !trimmedHint.includes('完成')
      ) {
        this.isBallShowingIdle = false;
        this.lastBallRecordId = undefined;
        this.setStatusText(`第 ${sequence} 题：${trimmedHint}`);
        void this.queueBallUpdate(
          activeBallToken,
          this.buildSearchingBallParams(sequence)
        );
      }
    };

    const onCancelClearTimer = (): void => {
      clearProgressTimer();
    };
    signal.onCancel(onCancelClearTimer);

    const solveOptions: SolveOptions = {
      cropRect,
      signal,
      onProgress,
      onStatusHint
    };

    try {
      let answer: SolvedAnswer | undefined = undefined;
      let solveFailed: boolean = false;
      let solveCanceledError: boolean = false;
      let solveMissingKeyError: boolean = false;
      let solveErrorMessage: string = '识题失败，截图已保留。';
      let solveBallErrorTitle: string = '识题失败';
      let solveBallErrorContent: string = '回应用重搜';

      try {
        answer = await activeSolver.solve(pixelMap, sequence, solveOptions);
      } catch (solveError) {
        solveFailed = true;
        if (solveError instanceof DeepSeekError) {
          if (solveError.code === 'CANCELED') {
            solveCanceledError = true;
          } else if (solveError.code === 'MISSING_KEY') {
            solveMissingKeyError = true;
            solveErrorMessage = MISSING_KEY_STATUS_MESSAGE;
            solveBallErrorTitle = '未配Key';
            solveBallErrorContent = '回应用设置';
          } else if (solveError.code === 'INVALID_KEY') {
            solveErrorMessage = this.sanitizeDisplayMessage(
              solveError.message,
              'DeepSeek API Key 无效或已过期，请检查后重新配置。'
            );
            solveBallErrorTitle = 'Key无效';
            solveBallErrorContent = '回应用检查';
          } else if (solveError.code === 'INSUFFICIENT_BALANCE') {
            solveErrorMessage = this.sanitizeDisplayMessage(
              solveError.message,
              'DeepSeek 账户余额不足，请充值后重试。'
            );
            solveBallErrorTitle = '余额不足';
            solveBallErrorContent = '回应用查看';
          } else if (solveError.code === 'RATE_LIMITED') {
            solveErrorMessage = this.sanitizeDisplayMessage(
              solveError.message,
              '请求过于频繁或触发限流，请稍后再试。'
            );
            solveBallErrorTitle = '请求限流';
            solveBallErrorContent = '稍后重试';
          } else if (solveError.code === 'NETWORK_ERROR') {
            solveErrorMessage = this.sanitizeDisplayMessage(
              solveError.message,
              '网络请求失败，请检查网络连接后重试。'
            );
            solveBallErrorTitle = '网络异常';
            solveBallErrorContent = '回应用重搜';
          } else {
            solveErrorMessage = this.sanitizeDisplayMessage(
              solveError.message,
              '识题失败，截图已保留。'
            );
            solveBallErrorTitle = '识题失败';
            solveBallErrorContent = '回应用重搜';
          }
        } else {
          const code = (solveError as BusinessError).code;
          if (typeof code === 'number') {
            solveErrorMessage = `识题失败（${code}），截图已保留。`;
          } else if (solveError instanceof Error) {
            solveErrorMessage = this.sanitizeDisplayMessage(solveError.message, '识题失败，截图已保留。');
          } else {
            solveErrorMessage = '识题失败，截图已保留。';
          }
        }
      } finally {
        signal.offCancel(onCancelClearTimer);
        clearProgressTimer();
        releaseSolveCounts();
      }

      if (signal.isCanceled() || solveCanceledError || !this.isCurrentSolve(recordId, solveToken)) {
        cleanupSolveRegistration();
        if (
          !this.isBallCapturing &&
          this.activeSolveCount === 0 &&
          this.activeBallSolveCount === 0 &&
          this.recordSolveTokens.size === 0
        ) {
          if (this.getRecords().length === 0) {
            this.nextSequence = 0;
          }
          if (this.ball !== undefined) {
            await this.syncIdleBallAfterTrialSolve();
          }
        }
        return;
      }

      cleanupSolveRegistration();

      if (!solveFailed && answer !== undefined) {
        const elapsedMs = Math.max(1, Date.now() - solveStartAt);
        const elapsedSeconds = (elapsedMs / 1000).toFixed(1);
        const baseDone = `已出答案 · ${solverName} · ${elapsedSeconds}s`;
        const doneMessage = sizeText.length > 0 ? `${baseDone} · ${sizeText}` : baseDone;
        const updated = this.updateRecord(recordId, {
          status: 'done',
          statusMessage: doneMessage,
          answer,
          modelName: solverName,
          elapsedMs
        });

        if (activeBallToken !== undefined && activeBallToken === this.ballSessionToken) {
          if (this.activeBallSolveCount > 0) {
            const remaining = this.activeBallSolveCount;
            this.isBallShowingIdle = false;
            this.lastBallRecordId = undefined;
            if (updated !== undefined) {
              this.setStatusText(`第 ${sequence} 题已完成，仍有 ${remaining} 题正在识别…`);
            } else {
              this.setStatusText(`仍有 ${remaining} 题正在后台识别…`);
            }
            await this.queueBallUpdate(
              activeBallToken,
              this.buildRemainingBusyBallParams(remaining)
            );
          } else if (updated !== undefined) {
            this.isBallShowingIdle = false;
            this.lastBallRecordId = recordId;
            this.setStatusText(`第 ${sequence} 题已完成：${answer.shortAnswer}`);
            await this.queueBallUpdate(
              activeBallToken,
              this.buildDoneBallParams(sequence, answer.shortAnswer)
            );
          } else {
            this.isBallShowingIdle = true;
            this.lastBallRecordId = undefined;
            await this.queueBallUpdate(activeBallToken, this.buildIdleBallParams());
          }
        } else if (ballSessionToken === undefined) {
          if (
            updated !== undefined &&
            this.ball !== undefined &&
            !this.isBallCapturing &&
            this.activeSolveCount === 0 &&
            this.activeBallSolveCount === 0 &&
            this.lastBallRecordId === recordId
          ) {
            this.isBallShowingIdle = false;
            this.setStatusText(`第 ${sequence} 题已完成：${answer.shortAnswer}`);
            await this.queueBallUpdate(
              this.ballSessionToken,
              this.buildDoneBallParams(sequence, answer.shortAnswer)
            );
          } else {
            await this.syncIdleBallAfterTrialSolve();
          }
        }
      } else {
        const updated = this.updateRecord(recordId, {
          status: 'error',
          statusMessage: solveErrorMessage,
          modelName: solverName,
          clearAnswer: true,
          clearElapsedMs: true
        });

        if (activeBallToken !== undefined && activeBallToken === this.ballSessionToken) {
          if (this.activeBallSolveCount > 0) {
            const remaining = this.activeBallSolveCount;
            this.isBallShowingIdle = false;
            this.lastBallRecordId = undefined;
            if (updated !== undefined) {
              this.setStatusText(`第 ${sequence} 题识题失败，仍有 ${remaining} 题正在识别…`);
            } else {
              this.setStatusText(`仍有 ${remaining} 题正在后台识别…`);
            }
            await this.queueBallUpdate(
              activeBallToken,
              this.buildRemainingBusyBallParams(remaining)
            );
          } else if (updated !== undefined) {
            this.isBallShowingIdle = false;
            this.lastBallRecordId = recordId;
            this.setStatusText(
              solveMissingKeyError
                ? MISSING_KEY_STATUS_MESSAGE
                : `第 ${sequence} 题识题失败：${solveErrorMessage}`
            );
            await this.queueBallUpdate(
              activeBallToken,
              this.buildErrorBallParams(solveBallErrorTitle, solveBallErrorContent)
            );
          } else {
            this.isBallShowingIdle = true;
            this.lastBallRecordId = undefined;
            await this.queueBallUpdate(activeBallToken, this.buildIdleBallParams());
          }
        } else if (ballSessionToken === undefined) {
          await this.syncIdleBallAfterTrialSolve();
        }
      }
    } finally {
      signal.offCancel(onCancelClearTimer);
      clearProgressTimer();
      cleanupSolveRegistration();
      releaseSolveCounts();
      this.suspendDelayGuard.releaseRef();
    }
  }

  private async syncIdleBallAfterTrialSolve(): Promise<void> {
    if (
      this.ball === undefined ||
      this.isBallCapturing ||
      this.activeSolveCount > 0 ||
      this.activeBallSolveCount > 0
    ) {
      return;
    }
    const records = this.getRecords();
    const showingDeletedRecord =
      this.lastBallRecordId !== undefined && !this.hasRecord(this.lastBallRecordId);
    const stuckBusyWithNoRecord = !this.isBallShowingIdle && this.lastBallRecordId === undefined;
    if (records.length === 0 || this.isBallShowingIdle || showingDeletedRecord || stuckBusyWithNoRecord) {
      this.isBallShowingIdle = true;
      this.lastBallRecordId = undefined;
      await this.queueBallUpdate(this.ballSessionToken, this.buildIdleBallParams(records.length));
    }
  }

  private queueBallUpdate(
    sessionToken: number,
    params: floatingBall.FloatingBallParams
  ): Promise<void> {
    if (sessionToken !== this.ballSessionToken || this.ball === undefined) {
      return Promise.resolve();
    }
    const updateSeq = ++this.ballUpdateSeq;
    const nextTask = this.ballUpdateChain.then(async () => {
      if (updateSeq !== this.ballUpdateSeq) {
        return;
      }
      await this.safeUpdateBall(sessionToken, params);
    });
    this.ballUpdateChain = nextTask.catch(() => {
      // Keep the update queue alive even if a single update rejects unexpectedly.
    });
    return nextTask;
  }

  private async safeUpdateBall(
    sessionToken: number,
    params: floatingBall.FloatingBallParams
  ): Promise<void> {
    if (sessionToken !== this.ballSessionToken || this.ball === undefined) {
      return;
    }
    try {
      await this.ball.updateFloatingBall(params);
    } catch (_error) {
      // Ignore update failures if the ball stopped concurrently.
    }
  }
}

export const floatingSearch: FloatingSearch = new FloatingSearch();
