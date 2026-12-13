# 墨屿酒馆本地 ChatGPT 套餐模式

仅供个人在自己的电脑上运行。酒馆账号、角色和历史来自本地 SQLite，与线上独立。请使用独立浏览器配置或专用端口，勿将本地服务转发到公网。此模式需要官方允许使用套餐的 ChatGPT 账号。登录本身不代表获得额度授权。

## Windows 桌面客户端

使用包含 MoyuPlan 文件夹的完整安装版或便携版。进入「模型与语音接口」，在对话模型页点击「ChatGPT 订阅」，确认后在系统浏览器授权。回到本机窗口选择模型即可进入本地角色书架，无需安装 Python。

本机资料保存在当前 Windows 用户的 %LOCALAPPDATA%\MoyuTavern\ChatGPT 目录。该目录与线上账号分开，同一 Windows 用户共享一个本机资料库。切换模型时，请先在本机窗口的「ChatGPT 订阅」中断开，再从原窗口重新连接。关闭窗口会结束本次连接，撤销账户授权请在 ChatGPT 设置中操作。

## 源码版首次准备

在仓库的 tavern_server 目录用 Python 3.12 创建独立环境。PowerShell 示例：

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements-chatgpt.txt
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000
```

在另一窗口从 tavern_app 目录启动独立的 Flutter Web 客户端。保持该窗口运行。

```powershell
flutter pub get
flutter run -d chrome --web-hostname 127.0.0.1 --web-port 8787 --dart-define=MOYU_LOCAL_PLAN=true
```

在打开的酒馆页面注册本地账号。此时只注册，先别发送消息。回到后端窗口按 Ctrl+C 结束普通服务。已有本地账号可跳过普通服务启动和注册。

## 启用订阅

在 tavern_server 目录运行以下命令，把示例邮箱换成本地酒馆账号邮箱。

```powershell
.\.venv\Scripts\python.exe local_chatgpt.py player@example.com
```

1. 在系统浏览器确认应用名为 Moyu Tavern，选择 ChatGPT 账号并单独同意使用套餐。若只想用订阅内额度，请在 ChatGPT 设置里关闭额外点数使用权限。
2. 在终端从官方返回的列表选择模型，等服务启动后刷新本地酒馆页面。该进程内，绑定账号的角色对话、重新生成和手动记忆草稿使用所选模型。自动摘要沿用原有会话开关，开启后也消耗套餐额度。原模型设置页仍可能显示之前的渠道，切换订阅模型需重启该进程。
3. 用不含隐私的测试角色发送一条短消息。确认收到完整回复，检查酒馆钱包流水和 ChatGPT 应用使用记录。角色设定、预设、世界书和相关历史将随请求发给 OpenAI。温度、top_p、最大输出长度等不支持的选项不发送。
4. 按 Ctrl+C 退出。进程会在访问令牌临近过期时自动刷新，收到 401 时如有刷新凭据会刷新并重试一次。若仍提示重新授权，源码版需重启本地服务，Windows 桥接模式可从模型选择中点击「接入 ChatGPT 订阅」。遇到 403，请按提示核查模型、工作区或地区限制。授权失败、超限或断流不会自动转到付费渠道。以后启动普通服务会恢复原模型设置。

访问令牌和刷新令牌只保留在进程内存中。data/local-chatgpt 保存本机标识、注册客户端 ID 和账号主体标识。需要解除授权时，在 ChatGPT 设置中撤销应用授权。不要分享 data 目录。

[官方接入说明](https://developers.openai.com/siwc/token-sharing-open-source) · [套餐使用与管理](https://help.openai.com/en/articles/20001542)
