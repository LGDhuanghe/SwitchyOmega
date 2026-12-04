# Gist 同步

此修改以 SwitchyOmega 的 MV2 版本为基础，用 GitHub Gist 同步替换浏览器账号同步。
同步文件为指定 Gist 中的 `SwitchyOmega.json`，与 ZeroOmega 的同步文件独立。

## 首次设置

1. 在 GitHub Gist 创建一个 **secret Gist**，先放入任意说明文件，例如 `说明.txt`。
2. 创建具有 `gist` 权限的 GitHub Token。
3. 打开 SwitchyOmega 的“导入/导出”页面，填写 Gist ID 或链接，以及 Token。
4. 点击“连接并启用 Gist 同步”。
   - Gist 中没有 `SwitchyOmega.json` 时，上传本机配置并启用同步。
   - Gist 中已有配置时，选择“使用远端配置”或“上传本地配置”。两者分别覆盖本机配置、远端配置。
5. 在其他设备上填写相同的 Gist ID 和有效的 Token，选择“使用远端配置”。

私密 Gist 仍可由知道链接的人访问，配置中也可能包含代理账号信息。请选择适合保存这些配置的 Gist。
Token 仅通过原有本地状态存储保存，不写入同步文件或配置备份，也不通过浏览器账号分发。

## 自动同步

- 本机配置发生变更后延迟合并上传。
- 启动时读取远端配置，运行期间每 5 分钟检查一次。
- 沿用 SwitchyOmega 的配置版本合并逻辑；已停用同步的情景模式仍保留原有处理方式。
- 网络失败时保留本机配置和待上传变更，上传失败后等待 30 秒重试。
- 启动时无法读取远端配置，不会将本机的整份旧配置作为待上传快照。
- 停用同步会取消后续检查和上传调度，等待已开始的 Gist 请求结束。
- 修改连接信息前先停用同步，重新连接时再次选择首次同步方向。
- Gist 中的其他文件不变；上传时也不修改 Gist 的描述。

多台设备同时写入仍可能发生竞争，GitHub Gist 的整文件写入不提供此实现所需的原子配置合并。
建议避免在多台设备上同时编辑同一配置；首次选择“上传本地配置”表示明确覆盖远端文件。

## 构建和产物

本次构建使用 Node.js 10.24.1、npm 2.15.12、Grunt CLI 1.2.0 和 Bower 1.8.14，
与原项目使用的构建工具配合。工具和缓存放在 `/tmp`，没有替换系统的 Node.js 或 npm。

按项目 README 安装依赖并完成 `npm run dev` 的本地模块链接后，在项目根目录逐模块构建：

```sh
for module in omega-pac omega-target omega-web omega-target-chromium-extension; do
  (cd "$module" && grunt) || exit 1
done
```

本环境中旧版 `grunt-hub` 汇总任务出现子进程标准输出兼容问题，以上逐模块构建方式已通过。
Node 入口的 `limiter` 调整为外部依赖，修复核心模块在 Node 测试中加载失败的问题。
浏览器端的依赖打包方式沿用原配置。
前端颜色控件固定为 `angular-spectrum-colorpicker` 1.4.5，Bower 直接读取其 npm 发布归档，
避免依赖无法获取的原 GitHub 仓库。

解压目录为 `omega-target-chromium-extension/build/`，可在支持 MV2 的浏览器中作为已解压扩展加载。
在扩展模块目录运行以下命令生成 ZIP：

```sh
grunt chromium-manifest compress
```

发布包位于 `omega-target-chromium-extension/release.zip`。ZIP 沿用项目原有打包流程，
包含 MV2 清单、设置页面、后台代码和依赖资源。

## 已完成的验证

2026 年 12 月 4 日验证结果：

- PAC 模块自动化测试：143 项通过。
- 配置同步自动化测试：14 项通过。
- Gist 存储及首次同步自动化测试：12 项通过。
- 所有模块构建、CoffeeScript 语法和代码风格检查通过。
- 发布 ZIP 校验通过，113 个文件，入口、图标和 Gist 中英文文案完整。
- `git diff --check` 通过。

另外使用两份临时 Chrome 114 配置加载构建后的 MV2 扩展，通过开发者工具拦截 Gist 请求并返回受控响应。
浏览器自动验证共 13 项通过，覆盖：

- 扩展后台和 Gist 设置页加载。
- 颜色选择器 1.4.5 的模型与控件双向绑定、颜色保存。
- 首次上传、Gist 链接解析、本地凭据保存和五分钟检查注册。
- 第二个实例首次连接时等待选择同步方向，以及下载远端配置。
- 本地修改自动上传，另一实例通过原生 alarm 拉取并应用。
- 删除情景模式后在另一实例同步删除。
- 保留 Gist 的其他文件及描述，配置和日志中没有 Token。
- 网络失败及无效 Token 时保留本机配置，恢复后清除错误状态。
- 停用后取消上传和定时检查，重载后台后仍保持停用。
- 实际导出的备份文件不包含 Token。
- 两个实例没有 JavaScript 未捕获异常。

尚未使用真实 GitHub Token 联调，也未验证不同机器、不同浏览器或真实 GitHub 限流环境。
多设备并发整文件写入的竞争仍是上述同步方式的限制。
