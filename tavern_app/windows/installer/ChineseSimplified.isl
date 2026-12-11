[LangOptions]
LanguageName=简体中文
LanguageID=$0804
LanguageCodePage=936
DialogFontName=Microsoft YaHei UI
DialogFontSize=9
WelcomeFontName=Microsoft YaHei UI
WelcomeFontSize=15

[Messages]
SetupAppTitle=墨屿酒馆安装向导
SetupWindowTitle=墨屿酒馆 · 桌面剧场版安装向导
UninstallAppTitle=卸载墨屿酒馆
UninstallAppFullTitle=卸载 %1

; 通用按钮
ButtonBack=< 上一步(&B)
ButtonNext=下一步(&N) >
ButtonInstall=立即安装(&I)
ButtonOK=确定
ButtonCancel=取消
ButtonYes=是(&Y)
ButtonYesToAll=全部为是(&A)
ButtonNo=否(&N)
ButtonNoToAll=全部为否(&O)
ButtonFinish=完成(&F)
ButtonBrowse=浏览(&R)...
ButtonWizardBrowse=浏览(&R)...
ButtonNewFolder=新建文件夹(&M)

; 欢迎页（二次元剧场高定引导）
WelcomeLabel1=欢迎来到墨屿酒馆
WelcomeLabel2=推开木门，今夜的故事由你执笔。%n%n墨屿酒馆 Windows 桌面剧场版已为你备好：%n  ✦ 原生 GPU 渲染 · 2K 双比例动态立绘硬解%n  ✦ 500 MB 本地高速缓存 · 二次切卡 0 延迟秒播%n  ✦ F11 真无边框全屏剧场 · 窗口记忆与桌面快捷键%n  ✦ 与网页端 / iPad / 安卓 App 实时云端同步%n%n默认安装至免管理员个人目录，点击「下一步」立即启程。
ClickNext=点击「下一步」继续，或点击「取消」退出安装。

; 目录选择页
WizardSelectDir=选择酒馆落脚之处
SelectDirDesc=你想将墨屿酒馆桌面剧场版安装到哪里？
SelectDirLabel3=安装程序将把 [name] 安置在以下个人目录（默认无需管理员权限）。
SelectDirBrowseLabel=点击「下一步」继续；如需更换位置，请点击「浏览」。
DiskSpaceGBLabel=至少需要 [gb] GB 可用磁盘空间。
DiskSpaceMBLabel=至少需要 [mb] MB 可用磁盘空间。
InvalidDirName=所选文件夹名称无效，请重新选择目录。
InvalidDrive=所选磁盘驱动器不存在或无法访问，请更换其他位置。
InvalidPath=请输入包含盘符的完整路径（例如 C:\MoyuTavern）。
DirDoesntExistTitle=目录尚不存在
DirDoesntExist=目录 %1 尚未创建，是否现在自动新建？
DirExistsTitle=目录已存在
DirExists=目录：%n%n%1%n%n已经存在，是否覆盖更新到该目录？

; 附加任务页
WizardSelectTasks=启程快捷方式
SelectTasksDesc=选择安装时一并为你准备的快捷入口
SelectTasksLabel2=勾选下列快捷方式后点击「下一步」：

; 准备安装页
WizardReady=准备点亮今夜灯火
ReadyLabel1=安装程序已准备好将 [name] 安装到你的电脑中。
ReadyLabel2a=点击「立即安装」开始布置；如需修改路径，请点击「上一步」。
ReadyLabel2b=点击「立即安装」开始布置。
ReadyMemoUserInfo=用户信息：
ReadyMemoDir=安装目录：
ReadyMemoType=安装模式：
ReadyMemoComponents=安装组件：
ReadyMemoGroup=开始菜单文件夹：
ReadyMemoTasks=附加快捷方式：

; 正在安装页
WizardInstalling=正在点亮今夜灯火…
InstallingLabel=正在为你布置墨屿酒馆桌面剧场与高清动态立绘引擎，请稍候片刻。
StatusExtractFiles=正在释放程序与高清剧场资源…
StatusCreateIcons=正在创建桌面与开始菜单快捷方式…
StatusCreateIniEntries=正在写入配置项…
StatusCreateRegistryEntries=正在写入用户级配置…
StatusRunProgram=正在收尾配置…
StatusRollback=正在回滚未完成的改动…

; 准备阶段与进程关闭
WizardPreparing=准备安装环境
PreparingDesc=正在检查文件占用并准备释放桌面剧场资源
ApplicationsFound=检测到以下正在运行的酒馆程序正在占用文件，建议自动关闭以顺利完成覆盖升级：
ApplicationsFound2=检测到以下正在运行的酒馆程序正在占用文件，安装程序可先自动关闭它们并在安装完成后重新启动：
CloseApplications=自动关闭相关程序(&A)
DontCloseApplications=暂不关闭(&D)

; 完成页
FinishedHeadingLabel=墨屿酒馆已就绪，静候入座
FinishedLabelNoIcons=墨屿酒馆桌面剧场版已安装完成。
FinishedLabel=墨屿酒馆桌面剧场版已安装完成，双击桌面或开始菜单图标即可随时推门而入。
ClickFinish=点击「完成」退出安装向导。

; 退出确认与卸载
ExitSetupTitle=退出安装
ExitSetupMessage=墨屿酒馆尚未安装完成。现在退出将中止本次安装，确定要退出吗？
ConfirmUninstall=确定要从电脑中卸载 %1 及其程序文件吗？（你的云端账号、角色卡与聊天记录仍安全保存在云端）
UninstallStatusLabel=正在从电脑中移除 %1，请稍候…
UninstalledAll=已成功将 %1 从电脑中移除。
UninstalledMost=已完成卸载 %1，部分本地缓存目录如有需要可手动清理。

[CustomMessages]
CreateDesktopIcon=创建桌面快捷方式（推荐）
AdditionalIcons=快捷方式：
LaunchProgram=立即推门进入 %1
