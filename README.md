# AutoConnectHUST

华科校园网自动认证脚本，解决「开机后需要手动打开认证页登录，导致自启动应用联网失败」的问题。

## 使用方法

### 1. 初始化配置

在项目目录打开 PowerShell：

```powershell
cd E:\CursorProject\autoconnectHUST
Copy-Item .\config.template.json .\config.json
```

然后编辑 `config.json`，重点确认：

- `LoginUrl`：认证接口（不是认证首页）
- `FormFields`：网关要求的字段（如 `userId`、`password`、`queryString`）
- `SuccessRegex`：登录成功响应判定
- `ProbeUrls` / `ProbeExpectedStatus`：联网检测规则

### 2. 保存账号密码

```powershell
.\setup-credential.ps1
```

执行后会弹出凭据输入框。凭据默认保存到：

- `%APPDATA%\AutoConnectHUST\credential.xml`

### 3. 手动测试登录

```powershell
powershell -ExecutionPolicy Bypass -File .\autologin.ps1
```

如果你想跳过“已联网检测”，强制测试登录流程：

```powershell
powershell -ExecutionPolicy Bypass -File .\autologin.ps1 -ForceLogin
```

### 4. 设置自动启动

默认（登录后触发）：

```powershell
.\install-task.ps1
```

开机触发（同时附带登录触发，双保险）：

```powershell
.\install-task.ps1 -RunAtStartup -StartupDelaySeconds 25
```

> 建议使用管理员 PowerShell 执行安装任务，避免权限不足导致任务注册失败。

## 日志与排错

日志文件位置：

- `%APPDATA%\AutoConnectHUST\autologin.log`

常见问题：

1. **重启后未自动运行**
   - 检查任务是否存在：`Get-ScheduledTask -TaskName "AutoConnectHUST"`
   - 用管理员权限重新执行安装命令。

2. **返回 `result":"fail"`**
   - 检查 `config.json` 中的接口和字段映射是否正确
   - 检查是否抓到了最新 `queryString`
   - 查看日志中是否出现“密码加密”相关警告

3. **提示拒绝访问（0x80070005）**
   - 以管理员身份打开 PowerShell 后重新安装计划任务

## 安全说明

- 凭据通过 Windows DPAPI 加密，仅能在**当前机器 + 当前用户**下解密使用。
- 请勿将包含真实账号信息的配置或日志上传到公开仓库。

