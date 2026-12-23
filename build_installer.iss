; MC 汉化启动器 - Inno Setup 打包脚本
; 用法: ISCC.exe build_installer.iss
; 注意: 只包含中文语言（本机无 English.isl）

#define MyAppName "MC 汉化启动器"
#define MyAppVersion "1.10.25"
#define MyAppPublisher "MC 汉化启动器"
#define MyAppExeName "mc_localizer_flutter.exe"
; 合法 GUID（豆包 C2：旧值含非 hex 字符且末段 13 位，无法被系统识别）
; AppId 保持不变：升级安装沿用同一卸载标识，不产生重复条目。
#define MyAppId "8E7C1B4A-2F5D-4A6B-9C3E-1B2C3D4E5F6A"

[Setup]
AppId={#MyAppId}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
; 卸载时显示的产品名（豆包 C2：属性页/卸载列表不再显示可执行文件名）
AppVerName={#MyAppName} {#MyAppVersion}
UninstallDisplayName={#MyAppName}
; 免管理员安装：默认装到用户目录，不触发 UAC（豆包 C2）
; 安装目录固定用纯英文品牌名 MCWorkshop（产品更名「MC 汉化启动器」），
; 避免中文安装路径在 Java/启动脚本/驱动层面的兼容性隐患。
; 老用户覆盖安装时 Inno 会沿用注册表里记录的旧目录（UsePreviousAppDir），不受影响。
DefaultDirName={localappdata}\MCWorkshop
PrivilegesRequired=lowest
; 仅 x64 架构（豆包 C2）
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DefaultGroupName={#MyAppName}
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
OutputDir=Output
OutputBaseFilename=MCWorkshop_Setup_v{#MyAppVersion}
; 安装包图标与软件图标一致
SetupIconFile=windows\runner\resources\app_icon.ico
; 版本资源：Inno 默认不写 FileVersion，导致右键属性「版本号」空白，
; 也让未签名的安装器在杀软/SmartScreen 眼里更可疑（豆包第五次复测实装项）
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductVersion={#MyAppVersion}
VersionInfoProductName={#MyAppName}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Setup
; 只包含中文，不显示语言选择框
ShowLanguageDialog=no
; 运行中覆盖：安装/卸载前**强制**关闭正在运行的旧版实例，不再弹窗让用户手动退出。
; force = 静默结束占用 {app} 目录文件的进程；yes = 弹询问框（旧行为）。
CloseApplications=force
RestartApplications=no
; 关键：Inno 默认只检测「[Files] 里明确列出且大小/时间戳会变」的文件是否被占用。
; 主程序 exe 在同版本覆盖安装时被判定为「未变化」而跳过替换，于是它的占用
; 不被识别，旧进程不会被关掉——导致 data 目录的文件替换被锁、安装"看起来没生效"。
; 这里用 CloseApplicationsFilter 兜住整个安装目录的 exe/dll，确保任何占用都能被识别。
CloseApplicationsFilter=*.exe,*.dll,*.so
; 注意：这里刻意**不设置 AppMutex**。Inno 检测到 AppMutex 存在时，会先提示
; 「程序正在运行，请关闭后重试」并阻塞安装——与"强制退出旧版"的目标冲突。
; 单实例由应用自身 lib/core/instance_guard.dart 的互斥量保证，不依赖安装器。

[Languages]
; 中文语言文件随仓库分发（windows/ChineseSimplified.isl）：新版 Inno Setup（6.7+）
; 不再自带该文件，CI 用新版安装器会直接编译失败。相对路径按本 .iss 所在目录解析。
Name: "chinesesimplified"; MessagesFile: "windows\ChineseSimplified.isl"

; 安装完成即建好默认目录，不必等首次启动。玩家在设置页改路径后，
; 程序会自动创建新的目录（便携版无安装过程，同样由启动时代码创建）。
[Dirs]
Name: "{app}\downloads\mods"
Name: "{app}\downloads\resourcepacks"
Name: "{app}\downloads\shaderpacks"
Name: "{app}\downloads\datapacks"
Name: "{app}\modpacks"
Name: "{app}\installed"

[Files]
; 不用 ignoreversion：覆盖安装时只替换真正变了的文件。
; 教训（1.7.34 实测）：所有条目都 ignoreversion 时，未变的 dll 也会被强行改名替换，
; 只要有一个 dll 被扫描/杀软/残留句柄短暂占用，Inno 就报
; 「MoveFile 失败；错误代码 183 -> 回滚」，用户看到的是装一半、exe 与 data 不同批，
; 随后启动即 0xc0000005 闪退。改为默认比较时间戳/大小后，未变文件直接跳过。
; 注意：同一版本重装不会覆盖已有文件，修复安装请先卸载或换目录用便携版。
Source: "build\windows\x64\runner\Release\{#MyAppExeName}"; DestDir: "{app}"
; 通配收全所有插件 DLL（desktop_drop 等），避免新增插件时漏打
Source: "build\windows\x64\runner\Release\*.dll"; DestDir: "{app}"
Source: "build\windows\x64\runner\Release\data\*"; DestDir: "{app}\data"; Flags: recursesubdirs createallsubdirs
; 一键联机组件（EasyTier core/cli/虚拟网卡驱动）内置：首次联机不再联网下载
Source: "components\easytier\*"; DestDir: "{app}\easytier"; Flags: recursesubdirs createallsubdirs
; 首次运行说明：SmartScreen / 杀软误报的处理步骤，装在根目录方便找到
Source: "components\首次运行说明.txt"; DestDir: "{app}"
; 授权与第三方声明必须随装分发：设置页与 README 都指向安装目录里的这两份文件，
; 不装进包用户就找不到，等于声明只存在于仓库里。
Source: "THIRD_PARTY_DATA.md"; DestDir: "{app}"
Source: "LICENSE"; DestDir: "{app}"

[InstallDelete]
; 只清历次安装中断留下的 Inno 临时文件（is-*.tmp）。
; 不要在这里删 dll / data 目录再让安装重写：本机实测覆盖安装会撞
; 「MoveFile 失败；错误代码 183」并整体回滚，而回滚无法把已删的程序文件还回来，
; 结果比不删更糟（目录被清空、exe 与 data 不同批 → 启动 0xc0000005 闪退）。
Type: files; Name: "{app}\is-*.tmp"
Type: files; Name: "{app}\data\is-*.tmp"
; 覆盖安装时清掉旧品牌遗留的快捷方式：Inno 升级会沿用上次的开始菜单组名，
; 旧名 lnk 不会被自动移除，桌面上会出现「新名 + 旧名」两个并存的入口。
; 只删本产品历史上用过的名字，不动用户自己建的快捷方式。
Type: files; Name: "{autodesktop}\MC 模组工坊.lnk"
Type: files; Name: "{group}\MC 模组工坊.lnk"
Type: files; Name: "{autodesktop}\MC 模组汉化器.lnk"
Type: files; Name: "{group}\MC 模组汉化器.lnk"

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Tasks]
; 默认勾选：不写 unchecked flag（Inno 7 的 Tasks 默认即选中）。
; 注意：覆盖安装会沿用上次选择，只有卸载后全新安装才看得到默认态。
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加任务:"

[Run]
; 默认不勾选「运行」：装完立刻拉起容易撞上「旧进程未完全退出 / 文件刚替换」
; 的状态，正是 0xc0000005 闪退的高发场景。用户想跑就自己勾或点桌面图标。
Filename: "{app}\{#MyAppExeName}"; Description: "运行 {#MyAppName}"; Flags: nowait postinstall skipifsilent unchecked

[Code]
// 路径体检：安装目录含中文/空格/特殊字符时给予提醒（可继续，不强阻）。
// 中文路径在游戏链路里偶发兼容性问题（Java 参数、启动脚本、驱动安装等）。
function PathNeedsAttention(const P: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to Length(P) do
    if (Ord(P[I]) > 127) or (P[I] = ' ') or (P[I] = #9) then
    begin
      Result := True;
      Exit;
    end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = wpSelectDir then
  begin
    if PathNeedsAttention(WizardDirValue) then
    begin
      if MsgBox(
        '检测到安装路径包含中文、空格或其他特殊字符：' + #13#10#13#10 +
        WizardDirValue + #13#10#13#10 +
        '建议使用纯英文、不含空格的安装路径。含中文/空格的路径可能导致游戏启动脚本、' +
        'Java 参数或联机组件出现兼容性问题。' + #13#10#13#10 +
        '仍要继续安装到该路径吗？',
        mbConfirmation, MB_YESNO) = IDNO then
        Result := False;
    end;
  end;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpFinished then
    WizardForm.FinishedLabel.Caption :=
      WizardForm.FinishedLabel.Caption + #13#10#13#10 +
      '提醒：游戏实例与整合包也请安装到纯英文路径（不含中文、空格与特殊字符），' +
      '以免影响启动、汉化安装与联机功能。';
end;

// 183 装前预检：覆盖安装前试探真实旧文件能否「改名→改回」。
// 背景：Inno 更新已存在文件时会先把它改名（MoveFile）。若该文件被扫描/杀软/
// 残留句柄占用，改名撞 ERROR_ALREADY_EXISTS(183) → 整体回滚，而回滚无法还原
// 已替换的程序文件，结果比不装更糟（exe 与 data 不同批 → 0xc0000005 闪退）。
// 根因已在 1.7.34 用「去掉 ignoreversion + CloseApplications=force」缓解；
// 这里再加一道装前探针：任一真实旧 exe/dll 改不动就中止，把失败挡在安装之前。
// 只在检测到已有旧安装时跑，全新安装不受影响。
// 装前主动结束正在运行的旧实例。
//
// 为什么不能只靠 CloseApplications=force：它依赖 Inno 对「[Files] 里会被替换
// 的文件」做占用检测，而同版本覆盖安装时主 exe 大小/时间戳未变、被判定跳过
// 替换，其占用就不会被识别。结果旧进程一直活着：安装器把 data 目录的新文件
// 写不进去（或写了但进程仍用旧的内存映像），用户看到的是「装完了功能却没变」。
//
// 这里按进程名结束，不依赖文件检测，且等待一小段时间让句柄释放。
procedure KillRunningInstances();
var
  ResultCode: Integer;
  TaskKill: String;
begin
  // 直接调 taskkill.exe 而不是经过 cmd /c：参数固定、不经命令行解析，
  // 也不受 cmd 元字符影响。
  TaskKill := ExpandConstant('{sys}\taskkill.exe');
  if not FileExists(TaskKill) then
    Exit;
  // /IM 按映像名匹配；/T 连带子进程；/F 强制。找不到进程时返回非 0，忽略即可。
  Exec(TaskKill, '/F /T /IM {#MyAppExeName}', '', SW_HIDE,
       ewWaitUntilTerminated, ResultCode);
  // 句柄释放有极短延迟，稍等再进探针，避免刚杀完还改不动名。
  Sleep(600);
end;

function ProbeRename(const Path: String): Boolean;
var
  Tmp: String;
begin
  Tmp := Path + '.precheck';
  // 上轮探针若中断可能留下 .precheck：先尝试还原，再尝试删除，避免卡死用户。
  if FileExists(Tmp) then
  begin
    if not FileExists(Path) then
      RenameFile(Tmp, Path);
    if FileExists(Tmp) then
      DeleteFile(Tmp);
  end;
  Result := RenameFile(Path, Tmp);
  if Result then
  begin
    // 改回原名的极短窗口内若有瞬时占用，再试一次。
    if not RenameFile(Tmp, Path) then
      Result := RenameFile(Tmp, Path);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ExePath: String;
  AppDir: String;
  FindRec: TFindRec;
  Failed: Boolean;
  LogPath: String;
  Line: String;
begin
  Result := '';
  ExePath := ExpandConstant('{app}\{#MyAppExeName}');
  // 全新安装（{app} 无旧 exe）不做预检，避免误判。
  if not FileExists(ExePath) then
    Exit;
  // 先主动结束正在运行的旧实例：CloseApplications=force 依赖 Inno 的文件占用
  // 检测，而同版本覆盖安装时主 exe 被判定「未变化」而跳过替换，其占用不被识别，
  // 旧进程就一直活着锁住 data 目录——表现为「装完了但功能没变」。
  // 这里按进程名直接结束，静默/交互模式都执行，比探测更确定。
  KillRunningInstances();
  // 静默安装也跑探针，只是失败处理方式不同（见文件末尾）。
  Failed := False;
  // 探针 1：主 exe。
  if not ProbeRename(ExePath) then
    Failed := True;
  // 探针 2：{app} 根下的 dll（覆盖安装时这批最常被改名替换）。
  if (not Failed) and FindFirst(ExpandConstant('{app}\*.dll'), FindRec) then
  begin
    try
      repeat
        if (FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then
        begin
          AppDir := ExpandConstant('{app}');
          if not ProbeRename(AppDir + '\' + FindRec.Name) then
          begin
            Failed := True;
            Break;
          end;
        end;
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
  // /PRECHECKLOG="路径"：把探针结果写盘，供自动化验证「静默安装里探针真的
  // 跑了」。不传这个参数时完全不写盘，正常安装零开销、零副作用。
  LogPath := ExpandConstant('{param:PRECHECKLOG|}');
  if LogPath <> '' then
  begin
    if Failed then
      Line := 'FAIL: 旧安装目录里的 exe/dll 改名失败（占用或残留 .precheck）'
    else
      Line := 'OK: 旧安装目录里的 exe/dll 均可改名';
    SaveStringToFile(LogPath, Line + #13#10, True);
  end;
  if Failed then
  begin
    if WizardSilent then
    begin
      // 静默时返回非空会走向导错误页，/SUPPRESSMSGBOXES 下没人点确认会挂死
      // 安装进程，所以默认只记日志、交给 CloseApplications=force 兜底。
      // 显式 /PRECHECKSTRICT=1 才直接中止（自动化验证拦截路径用）。
      if ExpandConstant('{param:PRECHECKSTRICT|0}') = '1' then
        Abort;
      Exit;
    end;
    Result :=
      '检测到旧版安装目录中的文件被占用（通常是安全软件正在扫描，或有残留进程锁定）。' + #13#10 +
      '继续安装可能触发「MoveFile 失败；错误代码 183」并整体回滚，' + #13#10 +
      '而回滚无法还原已替换的文件，可能导致程序装完无法启动。' + #13#10#13#10 +
      '建议：先关闭本程序与安全软件的「文档/文件夹保护」，稍后重试；' + #13#10 +
      '或退出程序后手动卸载旧版，再安装新版。';
  end;
end;

// 安装完整性标记：装完把「这批文件属于哪个版本」写进 data\build_info.json。
// 背景：便携版脚本 build_portable.py 会写这个文件，启动自检
// （lib/core/install_integrity.dart）用它与 exe 版本比对，防止覆盖安装只换了
// 一半文件导致引擎层闪退。但 Inno 安装包不写它——覆盖安装时旧标记残留
// （如 1.7.40 装到 1.7.41 上），自检误报「程序文件版本不一致」。
// 这里在安装收尾时按当前打包版本重写标记，覆盖安装后标记始终与 exe 一致。
procedure CurStepChanged(CurStep: TSetupStep);
var
  MarkerDir: String;
  MarkerPath: String;
  Payload: String;
begin
  if CurStep = ssPostInstall then
  begin
    MarkerDir := ExpandConstant('{app}\data');
    if not DirExists(MarkerDir) then
      ForceDirectories(MarkerDir);
    MarkerPath := MarkerDir + '\build_info.json';
    // 启动自检只比对 app 字段与 exe 版本；builtAt 由打包脚本写入精确时间，
    // 这里不调 GetDateTimeString（不同 Inno 版本签名不一致，曾触发 Type Mismatch）。
    Payload := '{' + #13#10 +
      '  "app": "{#MyAppVersion}",' + #13#10 +
      '  "builtAt": "",' + #13#10 +
      '  "channel": "release"' + #13#10 +
      '}';
    SaveStringToFile(MarkerPath, Payload, False);
  end;
end;
