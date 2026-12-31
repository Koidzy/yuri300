# yuri300

<div align="center">
  <strong>面向 Yamibo / 百合会内容浏览与阅读场景的第三方 Flutter 客户端</strong>
</div>

<p align="center">
  <img alt="License: GPL v3" src="https://img.shields.io/badge/License-GPLv3-blue.svg">
  <img alt="Development status" src="https://img.shields.io/badge/status-active%20development-orange">
</p>

yuri300 是一款面向 Yamibo / 百合会论坛的第三方 Android 客户端，将论坛浏览、收藏同步、漫画管理和小说阅读整合在同一个应用中。

本项目在 [QAQadws/y300](https://github.com/QAQadws/y300) 的基础上改造而来，主要改动：

- **修复内容解析**：原版在部分情境下无法解析帖子正文，只能跳转原帖查看。本项目移植并重构了 Discuz 帖子解析链路，补全小说章节切分与漫画识别判据，使漫画和小说内容可以直接在应用内解析阅读
- **新增每日更新**：新增更新流页面，实时聚合漫画与轻小说版块的最新动态，支持最新、最近回复、热度、精华四种排序
- 漫画支持纵向、LTR、RTL 多种阅读方向与章节下载；小说支持滚动与分页两种排版、简繁转换和书签管理

## 功能

- 浏览论坛、版块、帖子，支持登录、搜索、收藏、回复和发帖
- 同步论坛收藏，并整理为漫画或小说书架
- 更新流：实时查看漫画与轻小说版块的每日更新
- 漫画支持纵向、LTR、RTL 阅读，记录进度并提供章节下载
- 小说支持滚动与分页阅读、主题排版、简繁转换和书签
- 本地保存书架、历史、阅读状态、偏好设置与下载内容
- 支持缓存管理、深色模式和应用内更新

## 构建产物

Android 安装包名称格式：

```text
yuri300-v<version>.apk
```

目前仅提供适用于 `arm64-v8a` Android 设备的安装包。项目主体基于 Flutter，具备迁移至 iOS 的基础，但通知、应用更新等平台相关能力仍需适配。请只安装自行构建或可信来源的 APK

## 本地开发

环境要求：Flutter 3.47+（Dart 3.13+）、JDK 17 和 Android SDK。Dart 使用该 Flutter SDK 自带版本；具体 SDK 兼容范围以 [`pubspec.yaml`](./pubspec.yaml) 为准。

```bash
flutter pub get
flutter run
```

检查与构建：

```bash
dart format <本次修改的Dart文件>
flutter test
flutter analyze
flutter build apk --release --target-platform android-arm64
```

需要 release 签名时，在 `android/key.properties` 配置 keystore 路径、别名与密码。该文件连同 `*.jks`、`*.keystore` 已被 `.gitignore` 排除；不要提交签名文件、密码、账号凭据或包含认证信息的日志

## 设计参考

yuri300 的部分 UI 设计与交互参考自 [kodjodevf/mangayomi](https://github.com/kodjodevf/mangayomi)

小说阅读器的段落接续、渐隐和覆盖翻页动效参考了 [Wenku8_Flutter](https://github.com/mikufoxxx/Wenku8_Flutter) 的阅读器实现。yuri300 根据自身的 HTML 分页和阅读器结构实现并调整了这些效果

参考代码及其原始版权和许可声明见 Wenku8_Flutter 的 [NOTICE](https://github.com/mikufoxxx/Wenku8_Flutter/blob/master/NOTICE) 和 [LICENSE](https://github.com/mikufoxxx/Wenku8_Flutter/blob/master/LICENSE)。Wenku8_Flutter 的 Flutter 组合版本按 GNU GPL v3 分发；yuri300 源代码按 GPL-3.0-only 授权

## 免责声明

yuri300 不是 Yamibo / 百合会官方客户端。论坛帖子、漫画、小说、图片及其他内容归原作者或相应权利人所有。使用时请尊重原作者，并遵守 Yamibo 的相关规则

## 许可证

Copyright (c) 2026 QAQadws and contributors

本项目源代码依据 [GNU General Public License v3.0](./LICENSE) 授权，许可证标识为 `GPL-3.0-only`。第三方名称、商标、内容和用户数据不属于本项目源代码许可证的授权范围
