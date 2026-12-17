import 'strings.dart';

extension GitAccountsStrings on Strings {
  String get gitAccountInvalidInput => zh
      ? '请检查凭据名称、服务地址、用户名和密码或令牌。'
      : 'Check the credential name, host, username and password or token.';
  String get gitAccountInvalidSsh => zh
      ? '请检查名称、服务地址、SSH 用户名、密钥对和 SHA256 主机指纹。'
      : 'Check the name, host, SSH username, key pair and SHA256 host fingerprint.';
  String get gitAccountInvalidImport =>
      zh ? '请检查凭据名称和旧版用户名。' : 'Check the credential name and legacy username.';
  String get gitAccountsTitle => zh ? 'Git 凭据管理' : 'Git credentials';
  String get gitAccountAdd => zh ? '新增凭据' : 'Add credential';
  String get gitAccountPick => zh ? '选择 Git 凭据' : 'Choose Git credential';
  String get gitAccountAnonymous => zh ? '匿名访问' : 'Anonymous access';
  String get gitAccountEdit => zh ? '编辑凭据' : 'Edit credential';
  String get gitAccountIntro => zh
      ? '管理此设备上的账号。同一个账号可供多个项目使用。'
      : 'Manage accounts on this device. One account can be used across multiple projects.';
  String get gitAccountsEmpty =>
      zh ? '还没有保存的 Git 凭据。' : 'No Git credentials saved yet.';
  String get gitAccountDeleteHint => zh
      ? '删除凭据会解除所有关联，不会删除项目或远程仓库。'
      : 'Deleting a credential unlinks it from all projects. Projects and remote repositories are kept.';
  String gitAccountLinks(String count) => zh
      ? '已关联 $count 个远程仓库'
      : 'Linked to $count ${count == "1" ? "remote" : "remotes"}';
  String get gitAccountInvalid => zh ? '已失效' : 'Invalid';
  String get gitAccountNoMatches => zh
      ? '还没有匹配此服务和协议的凭据。'
      : 'No credentials match this service and protocol.';
  String get gitAccountOther => zh ? '其他方式' : 'Other options';
  String get gitAccountAnonymousHint =>
      zh ? '不发送账号或令牌' : 'No username or token is sent';
  String get gitAccountPickHint => zh
      ? '仅显示与当前服务、端口和协议匹配的账号。这里只更改当前项目的选择。'
      : 'Only accounts matching the service, port and protocol are shown. This choice only affects the current project.';
  String get gitAccountImport => zh ? '导入旧版凭据' : 'Import legacy credential';
  String get gitAccountImportHint => zh
      ? '输入旧版中为以下地址保存的用户名。导入后仍需确认绑定。'
      : 'Enter the username saved for this address in an earlier version. Confirm the link after importing.';
  String get gitAccountName => zh ? '凭据名称' : 'Credential name';
  String get gitAccountDuplicate =>
      zh ? '请使用不同的凭据名称。' : 'Choose a different credential name.';
  String get gitAccountHost => zh ? 'Git 服务地址' : 'Git host';
  String get gitAccountHostHint => zh
      ? '例如 gitee.com 或 git.example.com:8443'
      : 'e.g. gitee.com or git.example.com:8443';
  String get gitAccountUser => zh ? '用户名' : 'Username';
  String get gitAccountSshUser => zh ? 'SSH 用户名' : 'SSH username';
  String get gitAccountSecret => zh ? '密码或访问令牌' : 'Password or access token';
  String get gitAccountAuth => zh ? '身份验证' : 'Authentication';
  String get gitAccountSecure => zh
      ? '密码、令牌和密钥仅保存在此设备的系统安全存储中。'
      : 'Passwords, tokens and keys are kept only in secure system storage on this device.';
  String get gitAccountKeep => zh
      ? '已保存。无需更换时请留空。'
      : 'Saved. Leave blank to keep the existing credential.';
  String get gitAccountReplace =>
      zh ? '认证失败，请更换凭据。' : 'Authentication failed. Replace the credential.';
  String gitAccountProjects(String count) =>
      zh ? '关联的项目 · $count' : 'Linked projects · $count';
  String get gitAccountUnused => zh ? '暂无关联项目。' : 'No linked projects.';
  String get gitAccountShared => zh
      ? '更新此凭据会影响以上所有项目。'
      : 'Updating this credential affects all projects listed above.';
  String get gitAccountSaveChanges => zh ? '保存更改' : 'Save changes';
  String get gitAccountSave => zh ? '保存凭据' : 'Save credential';
  String get gitAccountSavePick => zh ? '保存并选用' : 'Save and select';
  String get gitAccountUnlink => zh ? '解除关联' : 'Unlink';
  String get gitAccountUnlinkTitle =>
      zh ? '解除此远程仓库的关联？' : 'Unlink this remote?';
  String gitAccountUnlinkHint(String name) => zh
      ? '此远程仓库将停止自动使用「$name」。其他项目仍可使用此凭据。'
      : 'This remote will stop using “$name” automatically. Other projects can still use this credential.';
  String gitAccountDeleteTitle(String name) =>
      zh ? '删除「$name」？' : 'Delete “$name”?';
  String gitAccountDeleteBody(String count) => zh
      ? '此设备将移除该凭据，$count 个远程仓库将解除关联。远程账号和本地文件不受影响。'
      : 'This device will remove the credential and unlink $count ${count == "1" ? "remote" : "remotes"}. Your remote account and local files are unaffected.';
  String get gitAccountConfirmDelete => zh ? '确认删除' : 'Confirm deletion';
}
