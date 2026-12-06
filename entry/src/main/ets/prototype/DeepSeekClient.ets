import { util } from '@kit.ArkTS';
import { BusinessError, Callback } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import {
  ConnectionTestResult,
  CropRect,
  QuestionSolver,
  SolveCancelSignal,
  SolvedAnswer,
  SolveOptions
} from './QuestionTypes';

export const DEEPSEEK_MODEL: string = 'deepseek-flash';
export const DEEPSEEK_BASE_URL: string = 'https://api.deepseek.com';

const MIN_CROP_PIXELS: number = 16;
const MAX_IMAGE_LONG_SIDE: number = 1600;
const JPEG_QUALITY: number = 82;
const STREAM_CONNECT_TIMEOUT_MS: number = 15000;
const STREAM_READ_TIMEOUT_MS: number = 120000;
const TEST_CONNECT_TIMEOUT_MS: number = 10000;
const TEST_READ_TIMEOUT_MS: number = 15000;
const MAX_RAW_PREVIEW_CHARS: number = 16384;
const MAX_SHORT_ANSWER_CHARS: number = 22;
const MAX_FALLBACK_ANSWER_CHARS: number = 120;

const SYSTEM_PROMPT: string =
  '你是一名专业、高效的拍照搜题助手。请根据用户提供的题目截图直接解题，先给答案再给解析，语言简洁直给，不要输出任何客套话或多余前后缀，数学公式尽量清晰易读。\n' +
  '当题目涉及较新事实、时事政策、最新数据或可能超出知识库截止时间的内容，且已提供联网搜索工具时，请主动使用联网搜索核实后再作答，输出仍严格保持以下 4 段格式。\n' +
  '请严格按以下 4 段顺序与标签输出：\n' +
  '【简短结论】用于悬浮球精简展示，仅输出单行最核心结果，严禁加「本题选」「答案是」「应填」等前缀及末尾句号，按题型严格遵守：\n' +
  '1. 选择题（单选/多选）且图片中能识别选项标号（如 A/B/C/D 或 ①②③④）：只输出正确选项标号（例如 B、ACD、①③，多选按顺序连写），不附带选项文字；\n' +
  '2. 选择题但图片中未标明或无法辨认选项标号：直接输出正确选项的精炼内容本身（切勿编造选项字母），控制在 16 字以内；\n' +
  '3. 填空题：直接输出需填入空格的最终答案（多空用「；」隔开），不带题目文字或提示词；\n' +
  '4. 判断题：只输出「对」或「错」；\n' +
  '5. 计算题、简答题、证明题等其他题型：只输出最核心的最终数值或结论，不超过 16 字。\n' +
  '【答案】直接给出清晰准确的最终答案\n' +
  '【题目】准确转写图片中的题干与选项（如有图表概括关键条件）\n' +
  '【解析】分步清晰写出解题过程';

export type DeepSeekErrorCode =
  'MISSING_KEY' |
  'INVALID_KEY' |
  'INSUFFICIENT_BALANCE' |
  'RATE_LIMITED' |
  'NETWORK_ERROR' |
  'HTTP_ERROR' |
  'CANCELED' |
  'EMPTY_RESPONSE' |
  'IMAGE_ERROR';

export interface DeepSeekRuntimeConfig {
  apiKey: string;
  thinkingEnabled: boolean;
  webSearchEnabled: boolean;
}

export class DeepSeekError extends Error {
  readonly code: string;
  readonly httpStatus?: number;

  constructor(code: string, message: string, httpStatus?: number) {
    super(message);
    this.name = 'DeepSeekError';
    this.code = code;
    this.httpStatus = httpStatus;
  }
}

interface DeepSeekThinkingOption {
  type: 'enabled' | 'disabled';
}

interface DeepSeekServerTool {
  type: 'deepseek_web_search';
}

interface DeepSeekImageUrlPayload {
  url: string;
}

interface DeepSeekContentPart {
  type: 'text' | 'image_url';
  text?: string;
  image_url?: DeepSeekImageUrlPayload;
}

interface DeepSeekChatMessage {
  role: 'system' | 'user';
  content: string | Array<DeepSeekContentPart>;
}

interface DeepSeekChatRequestBody {
  model: string;
  stream: boolean;
  thinking: DeepSeekThinkingOption;
  temperature?: number;
  tools?: Array<DeepSeekServerTool>;
  messages: Array<DeepSeekChatMessage>;
}

interface DeepSeekApiErrorBody {
  message?: string;
  type?: string;
  code?: string;
}

interface DeepSeekDeltaPayload {
  content?: string | null;
  reasoning_content?: string | null;
  annotations?: Array<Object>;
}

interface DeepSeekServerToolEvent {
  type?: string;
}

interface DeepSeekChoicePayload {
  index?: number;
  delta?: DeepSeekDeltaPayload;
  message?: DeepSeekDeltaPayload;
  finish_reason?: string | null;
  server_tool_event?: DeepSeekServerToolEvent;
  annotations?: Array<Object>;
}

interface DeepSeekStreamFrame {
  choices?: Array<DeepSeekChoicePayload>;
  error?: DeepSeekApiErrorBody;
}

interface DeepSeekModelEntry {
  id?: string;
}

interface DeepSeekModelsResponse {
  data?: Array<DeepSeekModelEntry>;
  error?: DeepSeekApiErrorBody;
}

interface TagMatch {
  tag: string;
  matchStart: number;
  contentStart: number;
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

function clampInt(value: number, min: number, max: number): number {
  const rounded = Math.round(value);
  if (rounded < min) {
    return min;
  }
  if (rounded > max) {
    return max;
  }
  return rounded;
}

function assertNotCanceled(signal?: SolveCancelSignal): void {
  if (signal !== undefined && signal.isCanceled()) {
    throw new DeepSeekError('CANCELED', '已取消本次识别。');
  }
}

function sanitizeErrorText(rawText: string, apiKey: string): string {
  let cleaned = rawText.replace(/\r?\n/g, ' ').trim();
  if (apiKey.length > 0) {
    cleaned = cleaned.split(apiKey).join('[REDACTED]');
  }
  cleaned = cleaned.replace(/sk-[A-Za-z0-9_-]{6,}/g, '[REDACTED]');
  if (cleaned.length > 160) {
    cleaned = `${cleaned.slice(0, 157)}...`;
  }
  return cleaned;
}

function extractServerErrorMessage(rawBody: string, apiKey: string): string {
  const trimmed = rawBody.trim();
  if (trimmed.length === 0) {
    return '';
  }
  try {
    const parsed = JSON.parse(trimmed) as DeepSeekStreamFrame;
    if (parsed !== null && parsed !== undefined && parsed.error !== undefined && typeof parsed.error.message === 'string') {
      return sanitizeErrorText(parsed.error.message, apiKey);
    }
  } catch (_error) {
    // Response body is not JSON; fall through without exposing raw body.
  }
  return '';
}

function mapHttpStatusToError(statusCode: number, rawBody: string, apiKey: string): DeepSeekError {
  if (statusCode === 401) {
    return new DeepSeekError('INVALID_KEY', 'DeepSeek API Key 无效或已过期，请检查后重新配置。', statusCode);
  }
  if (statusCode === 402) {
    return new DeepSeekError('INSUFFICIENT_BALANCE', 'DeepSeek 账户余额不足，请充值后重试。', statusCode);
  }
  if (statusCode === 429) {
    return new DeepSeekError('RATE_LIMITED', '请求过于频繁或触发限流，请稍后再试。', statusCode);
  }
  const detail = extractServerErrorMessage(rawBody, apiKey);
  const message = detail.length > 0
    ? `DeepSeek 服务请求失败（HTTP ${statusCode}）：${detail}`
    : `DeepSeek 服务请求失败（HTTP ${statusCode}），请稍后重试。`;
  return new DeepSeekError('HTTP_ERROR', message, statusCode);
}

function formatNetworkErrorMessage(error: BusinessError, apiKey: string): string {
  const code = typeof error.code === 'number' ? error.code : undefined;
  if (code === 201) {
    return '应用缺少网络访问权限（INTERNET），无法连接 DeepSeek。';
  }
  if (code === 2300006) {
    return '无法解析 DeepSeek 服务器地址，请检查网络连接。';
  }
  if (code === 2300007) {
    return '无法连接到 DeepSeek 服务器，请检查网络或代理设置。';
  }
  if (code === 2300028) {
    return '连接 DeepSeek 服务器超时，请检查网络后重试。';
  }
  if (code === 2300058 || code === 2300060 || code === 2300077) {
    return 'HTTPS 安全证书校验失败，请检查系统时间或网络环境。';
  }
  if (code !== undefined) {
    return `网络请求异常（错误码：${code}），请检查网络后重试。`;
  }
  if (typeof error.message === 'string' && error.message.trim().length > 0) {
    const safe = sanitizeErrorText(error.message, apiKey);
    if (safe.length > 0) {
      return `网络请求异常：${safe}`;
    }
  }
  return '网络请求失败，请检查网络连接后重试。';
}

function computeCropRegion(rect: CropRect, imgWidth: number, imgHeight: number): image.Region | undefined {
  if (
    !Number.isFinite(rect.left) ||
    !Number.isFinite(rect.top) ||
    !Number.isFinite(rect.width) ||
    !Number.isFinite(rect.height)
  ) {
    return undefined;
  }

  const normLeft = clampNumber(rect.left, 0, 1);
  const normTop = clampNumber(rect.top, 0, 1);
  const normRight = clampNumber(rect.left + rect.width, normLeft, 1);
  const normBottom = clampNumber(rect.top + rect.height, normTop, 1);

  const minWidth = Math.min(MIN_CROP_PIXELS, imgWidth);
  const minHeight = Math.min(MIN_CROP_PIXELS, imgHeight);

  let x = Math.floor(normLeft * imgWidth);
  let y = Math.floor(normTop * imgHeight);
  let right = Math.ceil(normRight * imgWidth);
  let bottom = Math.ceil(normBottom * imgHeight);

  x = clampInt(x, 0, Math.max(0, imgWidth - minWidth));
  y = clampInt(y, 0, Math.max(0, imgHeight - minHeight));
  right = clampInt(right, x + minWidth, imgWidth);
  bottom = clampInt(bottom, y + minHeight, imgHeight);

  let width = right - x;
  let height = bottom - y;
  if (width < minWidth) {
    width = minWidth;
    x = Math.max(0, imgWidth - width);
  }
  if (height < minHeight) {
    height = minHeight;
    y = Math.max(0, imgHeight - height);
  }

  if (x === 0 && y === 0 && width === imgWidth && height === imgHeight) {
    return undefined;
  }

  const size: image.Size = { width, height };
  const region: image.Region = { x, y, size };
  return region;
}

async function prepareImageDataUrl(
  screenshot: image.PixelMap | undefined,
  cropRect?: CropRect,
  signal?: SolveCancelSignal
): Promise<string> {
  if (screenshot === undefined) {
    throw new DeepSeekError('IMAGE_ERROR', '未获取到题目截图，无法识别。');
  }
  assertNotCanceled(signal);

  let copy: image.PixelMap | undefined = undefined;
  let packer: image.ImagePacker | undefined = undefined;

  try {
    try {
      copy = await screenshot.clone();
    } catch (_error) {
      throw new DeepSeekError('IMAGE_ERROR', '无法读取题目截图，截图可能已释放，请重新截题。');
    }

    assertNotCanceled(signal);

    const initialInfo = await copy.getImageInfo();
    const imgWidth = Math.floor(initialInfo.size.width);
    const imgHeight = Math.floor(initialInfo.size.height);
    if (imgWidth <= 0 || imgHeight <= 0) {
      throw new DeepSeekError('IMAGE_ERROR', '题目截图尺寸无效，无法识别。');
    }

    if (cropRect !== undefined) {
      const region = computeCropRegion(cropRect, imgWidth, imgHeight);
      if (region !== undefined) {
        await copy.crop(region);
      }
    }

    assertNotCanceled(signal);

    const currentInfo = await copy.getImageInfo();
    const maxSide = Math.max(currentInfo.size.width, currentInfo.size.height);
    if (maxSide > MAX_IMAGE_LONG_SIDE) {
      const scale = MAX_IMAGE_LONG_SIDE / maxSide;
      await copy.scale(scale, scale);
    }

    assertNotCanceled(signal);

    packer = image.createImagePacker();
    const packOptions: image.PackingOption = {
      format: 'image/jpeg',
      quality: JPEG_QUALITY
    };
    const jpegBuffer: ArrayBuffer = await packer.packToData(copy, packOptions);
    if (jpegBuffer.byteLength === 0) {
      throw new DeepSeekError('IMAGE_ERROR', '题目截图压缩失败，请重试。');
    }

    assertNotCanceled(signal);

    const base64Helper = new util.Base64Helper();
    const base64String = await base64Helper.encodeToString(new Uint8Array(jpegBuffer), util.Type.BASIC);
    if (base64String.length === 0) {
      throw new DeepSeekError('IMAGE_ERROR', '题目截图编码失败，请重试。');
    }

    return `data:image/jpeg;base64,${base64String}`;
  } catch (error) {
    if (error instanceof DeepSeekError) {
      throw error;
    }
    if (signal !== undefined && signal.isCanceled()) {
      throw new DeepSeekError('CANCELED', '已取消本次识别。');
    }
    throw new DeepSeekError('IMAGE_ERROR', '处理题目截图时发生异常，请重新截题。');
  } finally {
    if (packer !== undefined) {
      try {
        await packer.release();
      } catch (_error) {
        // Ignore ImagePacker release failure.
      }
      packer = undefined;
    }
    if (copy !== undefined) {
      try {
        await copy.release();
      } catch (_error) {
        // Ignore cloned PixelMap release failure.
      }
      copy = undefined;
    }
  }
}

function normalizeLineEndings(text: string): string {
  return text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
}

function firstNonEmptyLine(text: string): string {
  const lines = normalizeLineEndings(text).split('\n');
  for (let index = 0; index < lines.length; index++) {
    const cleaned = lines[index]
      .trim()
      .replace(/^#+\s*/, '')
      .replace(/^[-*•>\s]+/, '')
      .replace(/\*\*/g, '')
      .replace(/__/g, '')
      .trim();
    if (cleaned.length > 0) {
      return cleaned;
    }
  }
  return '';
}

const SHORT_ANSWER_PREFIX_PATTERNS: Array<RegExp> = [
  /^(?:正确|参考)?答案(?:(?:是|为)\s*[:：]?\s*|\s*[:：]\s*|\s+)/,
  /^(?:本题|该题)(?:应)?选\s*[:：]?\s*/,
  /^应(?:选|填)\s*[:：]?\s*/,
  /^故选\s*[:：]?\s*/,
  /^选\s*[:：]\s*/
];

function stripTrailingPeriod(text: string): string {
  let result = text.trim();
  while (result.length > 0) {
    if (result.endsWith('。')) {
      result = result.slice(0, result.length - 1).trim();
    } else if (result.endsWith('.') && !result.endsWith('..')) {
      result = result.slice(0, result.length - 1).trim();
    } else {
      break;
    }
  }
  return result;
}

function compactShortAnswer(text: string): string {
  let line = stripTrailingPeriod(firstNonEmptyLine(text).replace(/\s+/g, ' ').trim());

  for (let index = 0; index < SHORT_ANSWER_PREFIX_PATTERNS.length; index++) {
    const candidate = line.replace(SHORT_ANSWER_PREFIX_PATTERNS[index], '').trim();
    if (candidate.length > 0) {
      line = candidate;
    }
  }

  const optionLettersMatch = /^选\s*([A-H](?:[、,，\s]*[A-H])*)$/i.exec(line);
  if (optionLettersMatch !== null) {
    line = optionLettersMatch[1].replace(/[、,，\s]+/g, '').toUpperCase();
  } else {
    const circledOptionMatch = /^选\s*([①-⑧](?:[、,，\s]*[①-⑧])*)$/.exec(line);
    if (circledOptionMatch !== null) {
      line = circledOptionMatch[1].replace(/[、,，\s]+/g, '');
    }
  }

  line = stripTrailingPeriod(line);
  if (line.length <= MAX_SHORT_ANSWER_CHARS) {
    return line;
  }
  return `${line.slice(0, MAX_SHORT_ANSWER_CHARS - 1)}…`;
}

function findTagMatches(text: string, regex: RegExp): Array<TagMatch> {
  const matches: Array<TagMatch> = [];
  regex.lastIndex = 0;
  let result: RegExpExecArray | null = regex.exec(text);
  while (result !== null) {
    const fullMatch = result[0];
    const tag = result[1];
    let matchStart = result.index;
    if (fullMatch.startsWith('\n')) {
      matchStart += 1;
    }
    matches.push({
      tag,
      matchStart,
      contentStart: result.index + fullMatch.length
    });
    result = regex.exec(text);
  }
  return matches;
}

function appendSection(current: string, addition: string): string {
  const trimmed = addition.trim();
  if (trimmed.length === 0) {
    return current;
  }
  if (current.length === 0) {
    return trimmed;
  }
  return `${current}\n${trimmed}`;
}

export function parseStructuredAnswer(
  rawContent: string,
  rawReasoning: string = '',
  usedWebSearch: boolean = false
): SolvedAnswer {
  const normalizedContent = normalizeLineEndings(rawContent);
  const trimmedContent = normalizedContent.trim();
  const trimmedReasoning = normalizeLineEndings(rawReasoning).trim();

  if (trimmedContent.length === 0) {
    const emptyAnswer: SolvedAnswer = {
      shortAnswer: '',
      answer: '',
      questionText: '',
      analysis: ''
    };
    if (trimmedReasoning.length > 0) {
      emptyAnswer.reasoning = trimmedReasoning;
    }
    if (usedWebSearch) {
      emptyAnswer.usedWebSearch = true;
    }
    return emptyAnswer;
  }

  const lineTagRegex = /(?:^|\n)[ \t]*(?:#+[ \t]*)?(?:\*\*|__)?【(简短结论|答案|题目|解析)】(?:\*\*|__)?[ \t]*[:：]?[ \t]*/g;
  const inlineTagRegex = /(?:\*\*|__)?【(简短结论|答案|题目|解析)】(?:\*\*|__)?[ \t]*[:：]?[ \t]*/g;

  let matches = findTagMatches(normalizedContent, lineTagRegex);
  if (matches.length === 0) {
    matches = findTagMatches(normalizedContent, inlineTagRegex);
  }

  let shortAnswer: string = '';
  let answer: string = '';
  let questionText: string = '';
  let analysis: string = '';

  if (matches.length > 0) {
    const prefixText = normalizedContent.slice(0, matches[0].matchStart).trim();

    for (let index = 0; index < matches.length; index++) {
      const current = matches[index];
      const endPos = index + 1 < matches.length ? matches[index + 1].matchStart : normalizedContent.length;
      const body = normalizedContent.slice(current.contentStart, endPos);

      if (current.tag === '简短结论') {
        shortAnswer = appendSection(shortAnswer, body);
      } else if (current.tag === '答案') {
        answer = appendSection(answer, body);
      } else if (current.tag === '题目') {
        questionText = appendSection(questionText, body);
      } else if (current.tag === '解析') {
        analysis = appendSection(analysis, body);
      }
    }

    if (answer.length === 0) {
      if (shortAnswer.length > 0) {
        answer = shortAnswer;
      } else if (prefixText.length > 0) {
        answer = prefixText;
      } else if (analysis.length > 0) {
        const summaryLine = firstNonEmptyLine(analysis);
        answer = summaryLine.length > 0 ? summaryLine : analysis;
      } else {
        answer = trimmedContent;
      }
    }

    if (shortAnswer.length > 0) {
      shortAnswer = compactShortAnswer(shortAnswer);
    } else if (answer.length > 0) {
      shortAnswer = compactShortAnswer(answer);
    } else if (analysis.length > 0) {
      shortAnswer = compactShortAnswer(analysis);
    } else {
      shortAnswer = compactShortAnswer(trimmedContent);
    }
  } else {
    const headLine = firstNonEmptyLine(trimmedContent);
    shortAnswer = compactShortAnswer(headLine.length > 0 ? headLine : trimmedContent);
    if (trimmedContent.length <= MAX_FALLBACK_ANSWER_CHARS && trimmedContent.indexOf('\n') === -1) {
      answer = trimmedContent;
    } else if (headLine.length > 0) {
      answer = headLine;
    } else {
      answer = trimmedContent;
    }
    analysis = trimmedContent;
  }

  const solved: SolvedAnswer = {
    shortAnswer,
    answer,
    questionText,
    analysis
  };
  if (trimmedReasoning.length > 0) {
    solved.reasoning = trimmedReasoning;
  }
  if (usedWebSearch) {
    solved.usedWebSearch = true;
  }
  return solved;
}

export class DeepSeekSolver implements QuestionSolver {
  readonly name: string = DEEPSEEK_MODEL;
  private readonly getConfig: () => Promise<DeepSeekRuntimeConfig>;

  constructor(getConfig: () => Promise<DeepSeekRuntimeConfig>) {
    this.getConfig = getConfig;
  }

  async solve(
    screenshot: image.PixelMap | undefined,
    _sequence: number,
    options?: SolveOptions
  ): Promise<SolvedAnswer> {
    const signal = options?.signal;
    assertNotCanceled(signal);

    const config = await this.getConfig();
    assertNotCanceled(signal);

    const apiKey = config.apiKey.trim();
    if (apiKey.length === 0) {
      throw new DeepSeekError('MISSING_KEY', '尚未配置 DeepSeek API Key，请先在设置中填写并保存。');
    }

    const dataUrl = await prepareImageDataUrl(screenshot, options?.cropRect, signal);
    assertNotCanceled(signal);

    const userPromptText = options?.cropRect !== undefined
      ? '请识别并解答图片中已框选的这道题目，按指定四段格式输出。'
      : '请识别并解答图片中的主要题目（若有多题，优先解答最居中、最完整的一题），按指定四段格式输出。';

    const userParts: Array<DeepSeekContentPart> = [
      {
        type: 'text',
        text: userPromptText
      },
      {
        type: 'image_url',
        image_url: {
          url: dataUrl
        }
      }
    ];

    const messages: Array<DeepSeekChatMessage> = [
      {
        role: 'system',
        content: SYSTEM_PROMPT
      },
      {
        role: 'user',
        content: userParts
      }
    ];

    const requestBody: DeepSeekChatRequestBody = {
      model: DEEPSEEK_MODEL,
      stream: true,
      thinking: {
        type: config.thinkingEnabled ? 'enabled' : 'disabled'
      },
      messages
    };
    if (!config.thinkingEnabled) {
      requestBody.temperature = 0.2;
    }
    if (config.webSearchEnabled) {
      const webSearchTool: DeepSeekServerTool = { type: 'deepseek_web_search' };
      requestBody.tools = [webSearchTool];
    }

    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'Authorization': `Bearer ${apiKey}`,
      'Accept': 'text/event-stream'
    };

    const requestOptions: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: headers,
      extraData: JSON.stringify(requestBody),
      usingCache: false,
      connectTimeout: STREAM_CONNECT_TIMEOUT_MS,
      readTimeout: STREAM_READ_TIMEOUT_MS
    };

    const httpRequest = http.createHttp();
    const decoderOptions: util.TextDecoderOptions = { ignoreBOM: true };
    const textDecoder = util.TextDecoder.create('utf-8', decoderOptions);

    let canceled: boolean = false;
    let destroyed: boolean = false;
    let lineBuffer: string = '';
    let rawNonSsePreview: string = '';
    let hasReceivedSseFrame: boolean = false;
    let rawContent: string = '';
    let rawReasoning: string = '';
    let inlineStreamError: string = '';
    let usedWebSearch: boolean = false;

    const emitStatusHint = (hint: string): void => {
      if (canceled || (signal !== undefined && signal.isCanceled()) || options?.onStatusHint === undefined) {
        return;
      }
      try {
        options.onStatusHint(hint);
      } catch (_error) {
        // Ignore status hint callback failures so streaming continues cleanly.
      }
    };

    const emitProgress = (): void => {
      if (canceled || (signal !== undefined && signal.isCanceled()) || options?.onProgress === undefined) {
        return;
      }
      const partial = parseStructuredAnswer(rawContent, rawReasoning, usedWebSearch);
      try {
        options.onProgress(partial);
      } catch (_error) {
        // Ignore progress callback failures so streaming continues cleanly.
      }
    };

    const processSseLine = (rawLine: string): void => {
      const line = rawLine.endsWith('\r') ? rawLine.slice(0, rawLine.length - 1) : rawLine;
      const trimmedLine = line.trim();
      if (trimmedLine.length === 0 || trimmedLine.startsWith(':')) {
        return;
      }
      if (!trimmedLine.startsWith('data:')) {
        return;
      }

      hasReceivedSseFrame = true;
      const payload = trimmedLine.slice(5).trim();
      if (payload.length === 0 || payload === '[DONE]') {
        return;
      }

      try {
        const frame = JSON.parse(payload) as DeepSeekStreamFrame;
        if (frame === null || frame === undefined) {
          return;
        }
        if (frame.error !== undefined && typeof frame.error.message === 'string') {
          inlineStreamError = sanitizeErrorText(frame.error.message, apiKey);
          return;
        }
        if (!Array.isArray(frame.choices) || frame.choices.length === 0) {
          return;
        }
        const choice = frame.choices[0];
        if (choice === null || choice === undefined) {
          return;
        }

        const toolEvent = choice.server_tool_event;
        if (toolEvent !== null && toolEvent !== undefined) {
          if (toolEvent.type === 'call_started') {
            usedWebSearch = true;
            emitStatusHint('DeepSeek 正在联网检索…');
          } else if (toolEvent.type === 'call_completed') {
            usedWebSearch = true;
            emitStatusHint('联网检索完成，正在整理答案…');
          }
        }

        if (Array.isArray(choice.annotations) && choice.annotations.length > 0) {
          usedWebSearch = true;
        }

        const delta = choice.delta;
        if (delta === null || delta === undefined) {
          return;
        }

        if (Array.isArray(delta.annotations) && delta.annotations.length > 0) {
          usedWebSearch = true;
        }

        let changed: boolean = false;
        if (typeof delta.reasoning_content === 'string' && delta.reasoning_content.length > 0) {
          rawReasoning += delta.reasoning_content;
          changed = true;
        }
        if (typeof delta.content === 'string' && delta.content.length > 0) {
          rawContent += delta.content;
          changed = true;
        }
        if (changed) {
          emitProgress();
        }
      } catch (_error) {
        // Ignore malformed or non-JSON SSE data frames.
      }
    };

    const consumeDecodedText = (text: string): void => {
      if (text.length === 0) {
        return;
      }
      if (!hasReceivedSseFrame && rawNonSsePreview.length < MAX_RAW_PREVIEW_CHARS) {
        const remaining = MAX_RAW_PREVIEW_CHARS - rawNonSsePreview.length;
        rawNonSsePreview += text.length <= remaining ? text : text.slice(0, remaining);
      }

      lineBuffer += text;
      let newlineIndex = lineBuffer.indexOf('\n');
      while (newlineIndex !== -1) {
        const line = lineBuffer.slice(0, newlineIndex);
        lineBuffer = lineBuffer.slice(newlineIndex + 1);
        processSseLine(line);
        newlineIndex = lineBuffer.indexOf('\n');
      }
    };

    const onDataReceive: Callback<ArrayBuffer> = (chunk: ArrayBuffer) => {
      if (canceled || (signal !== undefined && signal.isCanceled())) {
        return;
      }
      if (chunk.byteLength === 0) {
        return;
      }
      const streamOptions: util.DecodeToStringOptions = { stream: true };
      const decoded = textDecoder.decodeToString(new Uint8Array(chunk), streamOptions);
      if (typeof decoded === 'string' && decoded.length > 0) {
        consumeDecodedText(decoded);
      }
    };

    const onDataEnd: Callback<void> = () => {
      // Stream tail is flushed deterministically after requestInStream resolves.
    };

    const cleanupHttp = (): void => {
      if (destroyed) {
        return;
      }
      destroyed = true;
      try {
        httpRequest.off('dataReceive', onDataReceive);
      } catch (_error) {
        // Ignore listener detach errors.
      }
      try {
        httpRequest.off('dataEnd', onDataEnd);
      } catch (_error) {
        // Ignore listener detach errors.
      }
      try {
        httpRequest.destroy();
      } catch (_error) {
        // Ignore destroy errors.
      }
    };

    const cancelHandler = (): void => {
      canceled = true;
      cleanupHttp();
    };

    httpRequest.on('dataReceive', onDataReceive);
    httpRequest.on('dataEnd', onDataEnd);
    signal?.onCancel(cancelHandler);

    try {
      if (canceled || (signal !== undefined && signal.isCanceled())) {
        throw new DeepSeekError('CANCELED', '已取消本次识别。');
      }

      const statusCode = await httpRequest.requestInStream(
        `${DEEPSEEK_BASE_URL}/chat/completions`,
        requestOptions
      );

      if (canceled || (signal !== undefined && signal.isCanceled())) {
        throw new DeepSeekError('CANCELED', '已取消本次识别。');
      }

      // Flush any residual UTF-8 bytes from the streaming decoder.
      try {
        const finalOptions: util.DecodeToStringOptions = { stream: false };
        const tailText = textDecoder.decodeToString(new Uint8Array(0), finalOptions);
        if (typeof tailText === 'string' && tailText.length > 0) {
          consumeDecodedText(tailText);
        }
      } catch (_error) {
        // Ignore flush error on empty trailing buffer.
      }

      if (lineBuffer.length > 0) {
        const pendingLine = lineBuffer;
        lineBuffer = '';
        processSseLine(pendingLine);
      }

      if (statusCode < 200 || statusCode >= 300) {
        throw mapHttpStatusToError(statusCode, rawNonSsePreview, apiKey);
      }

      // Handle non-SSE JSON fallback if an upstream proxy returned a standard chat completion JSON.
      if (!hasReceivedSseFrame && rawContent.length === 0 && rawNonSsePreview.trim().length > 0) {
        try {
          const fallbackFrame = JSON.parse(rawNonSsePreview.trim()) as DeepSeekStreamFrame;
          if (fallbackFrame !== null && fallbackFrame !== undefined) {
            if (fallbackFrame.error !== undefined && typeof fallbackFrame.error.message === 'string') {
              inlineStreamError = sanitizeErrorText(fallbackFrame.error.message, apiKey);
            } else if (Array.isArray(fallbackFrame.choices) && fallbackFrame.choices.length > 0) {
              const firstChoice = fallbackFrame.choices[0];
              if (firstChoice !== null && firstChoice !== undefined) {
                if (Array.isArray(firstChoice.annotations) && firstChoice.annotations.length > 0) {
                  usedWebSearch = true;
                }
                const message = firstChoice.message;
                if (message !== null && message !== undefined) {
                  if (Array.isArray(message.annotations) && message.annotations.length > 0) {
                    usedWebSearch = true;
                  }
                  if (typeof message.reasoning_content === 'string') {
                    rawReasoning = message.reasoning_content;
                  }
                  if (typeof message.content === 'string') {
                    rawContent = message.content;
                  }
                }
              }
            }
          }
        } catch (_error) {
          // Ignore non-JSON body.
        }
      }

      if (rawContent.trim().length === 0 && rawReasoning.trim().length === 0) {
        if (inlineStreamError.length > 0) {
          throw new DeepSeekError('HTTP_ERROR', `DeepSeek 服务返回异常：${inlineStreamError}`, statusCode);
        }
        throw new DeepSeekError('EMPTY_RESPONSE', '模型未返回有效解答内容，请重试或重新框选题目。');
      }

      if (rawContent.trim().length === 0 && rawReasoning.trim().length > 0) {
        return parseStructuredAnswer(rawReasoning, rawReasoning, usedWebSearch);
      }

      return parseStructuredAnswer(rawContent, rawReasoning, usedWebSearch);
    } catch (error) {
      if (canceled || (signal !== undefined && signal.isCanceled())) {
        throw new DeepSeekError('CANCELED', '已取消本次识别。');
      }
      if (error instanceof DeepSeekError) {
        throw error;
      }
      throw new DeepSeekError('NETWORK_ERROR', formatNetworkErrorMessage(error as BusinessError, apiKey));
    } finally {
      signal?.offCancel(cancelHandler);
      cleanupHttp();
    }
  }
}

export async function testDeepSeekConnection(apiKey: string): Promise<ConnectionTestResult> {
  const trimmedKey = apiKey.trim();
  if (trimmedKey.length === 0) {
    return {
      ok: false,
      message: '请先输入 DeepSeek API Key。'
    };
  }

  const startTime = Date.now();
  const httpRequest = http.createHttp();

  try {
    const headers: Record<string, string> = {
      'Authorization': `Bearer ${trimmedKey}`
    };
    const requestOptions: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      header: headers,
      expectDataType: http.HttpDataType.STRING,
      usingCache: false,
      connectTimeout: TEST_CONNECT_TIMEOUT_MS,
      readTimeout: TEST_READ_TIMEOUT_MS
    };

    const response = await httpRequest.request(`${DEEPSEEK_BASE_URL}/models`, requestOptions);
    const latencyMs = Math.max(1, Date.now() - startTime);
    const statusCode = response.responseCode;

    if (statusCode >= 200 && statusCode < 300) {
      let hasFlashModel: boolean = false;
      try {
        let parsed: DeepSeekModelsResponse | undefined = undefined;
        if (typeof response.result === 'string' && response.result.trim().length > 0) {
          parsed = JSON.parse(response.result) as DeepSeekModelsResponse;
        } else if (response.result instanceof ArrayBuffer && response.result.byteLength > 0) {
          const decoderOpts: util.TextDecoderOptions = { ignoreBOM: true };
          const decoder = util.TextDecoder.create('utf-8', decoderOpts);
          const decodeOpts: util.DecodeToStringOptions = { stream: false };
          const bodyText = decoder.decodeToString(new Uint8Array(response.result), decodeOpts);
          if (bodyText.trim().length > 0) {
            parsed = JSON.parse(bodyText) as DeepSeekModelsResponse;
          }
        } else if (response.result !== null && response.result !== undefined && typeof response.result === 'object') {
          parsed = response.result as DeepSeekModelsResponse;
        }
        if (parsed !== undefined && Array.isArray(parsed.data)) {
          for (let index = 0; index < parsed.data.length; index++) {
            const entry = parsed.data[index];
            if (entry !== null && entry !== undefined && entry.id === DEEPSEEK_MODEL) {
              hasFlashModel = true;
              break;
            }
          }
        }
      } catch (_error) {
        hasFlashModel = false;
      }

      if (hasFlashModel) {
        return {
          ok: true,
          message: `连接成功，已检测到 ${DEEPSEEK_MODEL} 模型（${latencyMs} ms）。`,
          latencyMs
        };
      }
      return {
        ok: true,
        message: `连接成功（${latencyMs} ms），未在模型列表中显式检测到 ${DEEPSEEK_MODEL}，仍可尝试搜题。`,
        latencyMs
      };
    }

    if (statusCode === 401) {
      return {
        ok: false,
        message: 'API Key 无效或已过期，请检查后重新输入。',
        latencyMs
      };
    }
    if (statusCode === 402) {
      return {
        ok: false,
        message: 'DeepSeek 账户余额不足，请充值后再试。',
        latencyMs
      };
    }
    if (statusCode === 429) {
      return {
        ok: false,
        message: '请求频率超限，请稍后再测试连接。',
        latencyMs
      };
    }
    return {
      ok: false,
      message: `连接失败（HTTP ${statusCode}），请稍后重试。`,
      latencyMs
    };
  } catch (error) {
    const latencyMs = Math.max(1, Date.now() - startTime);
    return {
      ok: false,
      message: formatNetworkErrorMessage(error as BusinessError, trimmedKey),
      latencyMs
    };
  } finally {
    try {
      httpRequest.destroy();
    } catch (_error) {
      // Ignore destroy errors.
    }
  }
}
