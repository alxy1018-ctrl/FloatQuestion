# 浮窗搜题

在鸿蒙手机上，用闪控球截取当前题目，交给 DeepSeek 解答，再手动切回应用查看结果。

## 使用方法

1. 打开应用，在设置里填入自己的 DeepSeek API Key，保存后可测试连通性。
2. 开启闪控球并允许截屏。切到题目页面后点击闪控球。
3. 切回浮窗搜题，打开最新记录查看答案。截图里有多道题时，可以框选一道题后重搜。

应用使用 DeepSeek 官方 `deepseek-flash` 模型，支持流式输出，可在设置里开启思考模式或联网搜索。

## 本地构建

需要 DevEco Studio 和 HarmonyOS SDK 26.0.0。工程使用 ArkTS 和 ArkUI。

1. 将根目录的 `build-profile.json5.example` 复制为 `build-profile.json5`，然后用 DevEco Studio 打开工程。
2. 同步依赖并构建 `entry` 模块。
3. 如需安装到真机，请在 DevEco Studio 配置自己的调试签名。跨应用闪控球需要为自己的 App ID 获得 `ohos.permission.USE_FLOAT_BALL`，并将该权限加入签名 Profile。

基于本仓库独立开发时，请按需修改 `AppScope/app.json5` 中的应用包名，使它和你在华为开发者中心登记的包名一致。

## 截图和 API Key

搜题时，应用将当前截图或框选区域，以及请求所需的 API Key 发送至 DeepSeek 官方接口。保存后的 Key 通过 HarmonyOS Asset Store 存在本机，可以在应用设置里清除。请使用自己的 Key，并避免截图中包含账号或其他个人信息。

## 开源许可证

项目采用 [MIT License](LICENSE)。
