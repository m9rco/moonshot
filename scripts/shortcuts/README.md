# Moonshot 自动更新

这套快捷指令只更新 Moonshot。构建 18 加入「检查 Moonshot 构建和灵动岛扩展」，读取本机主程序的构建号，核对实时活动开关、WidgetKit 扩展的可执行文件、版本和构建号。它不会启动任务。扩展通过检查后，仍要靠实际任务验证灵动岛的显示。

## 在 iPhone 上首次使用

在 SideStore 刷新 Marco Private Source，在 News 打开「Moonshot 自动更新 · 快捷指令」。页面可复制订阅地址和下载签名文件。如果内置浏览器不能下载，用 Safari 打开页面，再下载 ZIP 并在「文件」中解压。

1. 连接 Wi-Fi，确认 SideStore 和 LocalDevVPN 能正常安装应用。优先选择不会影响其他 VPN 的时间。指令会在安装成功后断开 LocalDevVPN，即使开始前它已经连接。
2. 在 SideStore 的 Settings → Advanced Settings → User Customizations 关闭 Customize App Extensions。它会影响所有应用。已装的 Moonshot 应先有灵动岛扩展。如果之前移除了扩展，先开启询问，从源重新安装并选 Keep App Extensions，再关闭询问。
3. 从「文件」打开已签名的指令。导入升级或更新指令时，填写 Marco Private Source 的完整 HTTPS 订阅地址，包含末尾的 /apps.json。请勿把填好地址的副本发给其他人。签名文件只含地址的 SHA-256 校验值和应用标识。
4. 如果现在装的是 17，先导入并运行一次「Moonshot 首次升级 18」。它只接受首次发布的 18 号包。已经是 18 或更新版本时跳过这一步。如果准备保留 SideStore 内现有的源关联，也可在 My Apps 手动更新至 18。
5. 安装 18 后导入「Moonshot 自动更新」和「Moonshot 断开更新隧道」。第一次在解锁状态运行并处理系统权限。日常更新会读取已装构建号，有新版才下载安装。同版或更高版本会静默结束。清理指令没有待处理的更新标记时也会静默结束。
6. 在 iPhone「快捷指令 → 自动化」添加两条每日定时任务，选择「立即运行」。建议 03:15 运行「Moonshot 自动更新」，03:30 运行「Moonshot 断开更新隧道」。不要给首次升级指令设定时。错开已有的续签时间。

## 故障处理

- 新包下载并通过校验后，指令写入 pending 标记，启动 LocalDevVPN，等待 8 秒再让 SideStore 安装。成功后先断开 VPN、复位标记，再检查实际安装版本和扩展。标记是「快捷指令」默认文件夹中的 Moonshot-VPN-*.txt，不含订阅地址。首次请授权文件读写和网络访问。
- 如果系统在安装中终止指令，后续动作不会运行。清理指令只在读到 pending 时请求断开 LocalDevVPN。若需要立即恢复，确认安装已结束后手动运行清理指令并核对 VPN 状态。请勿在安装进行中运行清理。若另一次定时任务也被系统跳过，VPN 有可能仍处于连接状态。
- 发现「无法读取无线网络」时检查 Wi-Fi 和快捷指令的网络名称访问权限。提示 DeviceEndpointNotInitialized 时，重新连接 LocalDevVPN，待连接稳定后重试。若提示找不到 VPN 动作，可以把两个操作分别替换成 LocalDevVPN 提供的启用、停用操作。
- 使用 SideStore 的 Install IPA 文件安装动作。它与源详情的 Update 操作不同，升级后请核对 My Apps 的源关联。自动更新本身直接读取清单，续签仍由 SideStore 处理。iOS 可能要求解锁或首次授权。
- 这套指令只面向本机的私有源。发布器把 Moonshot 排在首项，按构建号递增，使用 Moonshot-版本-构建.ipa 命名，清单与文件来自同一可信服务器。SHA-256 用于发现损坏和不一致，日常更新不提供独立于私有源的发行者验证。

## 在 Mac 重新生成

在仓库根目录运行以下命令。TEAM_ID 使用实际给 SideStore 和 Moonshot 签名的十位团队标识。默认使用当前的 LocalDevVPN 动作，如设备只有分开的 Start 与 Stop 动作，可附加 --legacy-vpn。

```sh
python3 -B scripts/shortcuts/test_moonshot_update.py
python3 -B scripts/shortcuts/moonshot_update.py --team "$TEAM_ID"
```

生成器读取 ~/.config/redlander/sidestore-source.json 和已发布的 target/Moonshot-0.2.4-18.ipa。可通过 --config 和 --bootstrap 指定文件。请保留原始构建 18 的 IPA，重新构建可能导致哈希变化。生成器调用 Apple 的 shortcuts sign，已签名文件保存在 target/Shortcuts 下。不要提交私有配置或个性化的快捷指令。离线测试模拟了网络、安装和 VPN 动作，无法证明真机已完成授权或能在锁屏时运行。
