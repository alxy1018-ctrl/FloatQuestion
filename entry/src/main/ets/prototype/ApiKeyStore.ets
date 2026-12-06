import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { asset } from '@kit.AssetStoreKit';
import { BusinessError } from '@kit.BasicServicesKit';

const API_KEY_ALIAS: string = 'float_question_deepseek_api_key';
const PREFS_NAME: string = 'float_question_settings';
const KEY_THINKING_ENABLED: string = 'deepseek_thinking_enabled';
const KEY_WEB_SEARCH_ENABLED: string = 'deepseek_web_search_enabled';

function encodeUtf8(text: string): Uint8Array {
  if (text.length === 0) {
    return new Uint8Array(0);
  }
  const encoder = util.TextEncoder.create('utf-8');
  const bytes: Uint8Array | undefined = encoder.encodeInto(text);
  return bytes !== undefined ? bytes : new Uint8Array(0);
}

function decodeUtf8(bytes: Uint8Array): string {
  if (bytes.byteLength === 0) {
    return '';
  }
  const options: util.TextDecoderOptions = { ignoreBOM: true };
  const decoder = util.TextDecoder.create('utf-8', options);
  const decodeOptions: util.DecodeToStringOptions = { stream: false };
  return decoder.decodeToString(bytes, decodeOptions);
}

function extractErrorCode(error: BusinessError): number | undefined {
  return typeof error.code === 'number' ? error.code : undefined;
}

export function maskApiKey(apiKey: string): string {
  const trimmed = apiKey.trim();
  if (trimmed.length === 0) {
    return '';
  }
  if (trimmed.length <= 4) {
    return '****';
  }
  if (trimmed.length < 8) {
    return `****${trimmed.slice(-2)}`;
  }
  const prefix = trimmed.startsWith('sk-') ? 'sk-' : trimmed.slice(0, 3);
  const suffix = trimmed.slice(-4);
  return `${prefix}****${suffix}`;
}

export async function loadApiKey(): Promise<string> {
  const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
  query.set(asset.Tag.ALIAS, encodeUtf8(API_KEY_ALIAS));
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);

  try {
    const results: Array<asset.AssetMap> = await asset.query(query);
    if (results.length === 0) {
      return '';
    }
    const secret = results[0].get(asset.Tag.SECRET);
    if (secret instanceof Uint8Array) {
      return decodeUtf8(secret).trim();
    }
    return '';
  } catch (error) {
    const code = extractErrorCode(error as BusinessError);
    if (code === asset.ErrorCode.NOT_FOUND) {
      return '';
    }
    throw new Error(code !== undefined ? `读取安全密钥失败（错误码：${code}）。` : '读取安全密钥失败。');
  }
}

export async function saveApiKey(apiKey: string): Promise<void> {
  const trimmed = apiKey.trim();
  if (trimmed.length === 0) {
    await clearApiKey();
    return;
  }

  const attributes: asset.AssetMap = new Map<asset.Tag, asset.Value>();
  attributes.set(asset.Tag.SECRET, encodeUtf8(trimmed));
  attributes.set(asset.Tag.ALIAS, encodeUtf8(API_KEY_ALIAS));
  attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
  attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
  attributes.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);

  try {
    await asset.add(attributes);
  } catch (error) {
    const code = extractErrorCode(error as BusinessError);
    throw new Error(code !== undefined ? `保存安全密钥失败（错误码：${code}）。` : '保存安全密钥失败。');
  }
}

export async function clearApiKey(): Promise<void> {
  const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
  query.set(asset.Tag.ALIAS, encodeUtf8(API_KEY_ALIAS));

  try {
    await asset.remove(query);
  } catch (error) {
    const code = extractErrorCode(error as BusinessError);
    if (code === asset.ErrorCode.NOT_FOUND) {
      return;
    }
    throw new Error(code !== undefined ? `清除安全密钥失败（错误码：${code}）。` : '清除安全密钥失败。');
  }
}

export async function loadThinkingEnabled(context: common.Context): Promise<boolean> {
  try {
    const options: preferences.Options = { name: PREFS_NAME };
    const store = await preferences.getPreferences(context, options);
    const value = await store.get(KEY_THINKING_ENABLED, false);
    return typeof value === 'boolean' ? value : false;
  } catch (_error) {
    return false;
  }
}

export async function saveThinkingEnabled(context: common.Context, enabled: boolean): Promise<void> {
  try {
    const options: preferences.Options = { name: PREFS_NAME };
    const store = await preferences.getPreferences(context, options);
    await store.put(KEY_THINKING_ENABLED, enabled);
    await store.flush();
  } catch (error) {
    const code = extractErrorCode(error as BusinessError);
    throw new Error(code !== undefined ? `保存思考模式设置失败（错误码：${code}）。` : '保存思考模式设置失败。');
  }
}

export async function loadWebSearchEnabled(context: common.Context): Promise<boolean> {
  try {
    const options: preferences.Options = { name: PREFS_NAME };
    const store = await preferences.getPreferences(context, options);
    const value = await store.get(KEY_WEB_SEARCH_ENABLED, true);
    return typeof value === 'boolean' ? value : true;
  } catch (_error) {
    return true;
  }
}

export async function saveWebSearchEnabled(context: common.Context, enabled: boolean): Promise<void> {
  try {
    const options: preferences.Options = { name: PREFS_NAME };
    const store = await preferences.getPreferences(context, options);
    await store.put(KEY_WEB_SEARCH_ENABLED, enabled);
    await store.flush();
  } catch (error) {
    const code = extractErrorCode(error as BusinessError);
    throw new Error(code !== undefined ? `保存联网搜索设置失败（错误码：${code}）。` : '保存联网搜索设置失败。');
  }
}
