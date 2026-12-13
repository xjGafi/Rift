<p align="center">
  <img src="docs/images/icon.png" width="112" alt="Rift 应用图标">
</p>
<h1 align="center">Rift</h1>
<p align="center">用 CapsLock 和数字键，在 Mac 上直达指定窗口。</p>
<p align="center"><a href="https://github.com/xjGafi/Rift/releases/latest">下载 Rift</a> · macOS 13+ · Apple Silicon / Intel</p>

## 为什么用 Rift？

把 Safari 绑到 `1`，Xcode 绑到 `2`。写代码时按 `CapsLock + 1` 查文档，再按一次就回到 Xcode。

<table>
  <tr>
    <td><img src="docs/images/menu-slots.png" width="229" alt="Rift 菜单中，1 绑定 Safari，2 绑定 Xcode"></td>
    <td>
      <strong>绑定当前窗口</strong><br>
      <kbd>CapsLock</kbd> + <kbd>Shift</kbd> + <kbd>1</kbd><br><br>
      <img src="docs/images/hud-bound.png" width="149" alt="1 Safari 已绑定"><br><br>
      <strong>切换窗口或启动应用</strong><br>
      <kbd>CapsLock</kbd> + <kbd>1</kbd><br><br>
      <img src="docs/images/launch.png" width="135" alt="1 Safari 启动">
    </td>
  </tr>
</table>

## 功能

- **十个快捷键**　用主键盘数字行的 `1–9` 和 `0` 绑定窗口。重新绑定同一个数字即可替换。
- **一键往返**　自动还原最小化的窗口。再按一次切回上一个窗口。如果没有可返回的窗口，Rift 会尝试最小化当前窗口。
- **按需重开**　窗口关闭或应用退出后，用原快捷键重新打开应用。恢复哪个文件或工作区由应用决定。
- **记住绑定**　重启 Rift 或电脑后保留绑定，使用快捷键时才查找窗口或启动应用。
- **菜单栏**　查看、切换或清空绑定，按需开启「单按 CapsLock 触发 Esc」和「开机自启」。

## 安装

### 直接下载

1. 从 [GitHub Releases](https://github.com/xjGafi/Rift/releases/latest) 下载以 `macOS-universal.zip` 结尾的文件。
2. 解压，将 `Rift.app` 拖入「应用程序」并打开。
3. 在「系统设置 → 隐私与安全性 → 辅助功能」中允许 Rift。

下载包使用临时签名，未经 Apple 公证，macOS 可能阻止首次打开。

### 从源码构建

```sh
git clone https://github.com/xjGafi/Rift.git
cd Rift
make install
```

只打包不安装可运行 `make bundle`，生成 `.build/Rift.app`。运行 `swift test` 执行测试。

### 卸载

关闭「开机自启」并退出 Rift，删除「应用程序」中的 Rift，或在源码目录运行 `make uninstall`。如需删除已保存的绑定，请在退出前选择「清空所有绑定」。

## 工作原理

| 组件 | 实现 |
| --- | --- |
| 内置键盘 | `hidutil` 将 CapsLock 映射为 F18，`CGEventTap` 识别组合键。 |
| 外接键盘 | 通过 IOKit 独占可接管的键盘，将普通按键重新发送给系统。 |
| 窗口切换 | 通过辅助功能接口聚焦窗口，动态加载私有接口辅助跨桌面切换。 |
| 绑定恢复 | 在本机保存应用信息和窗口标识，应用未重启时优先匹配窗口编号，否则用标题摘要查找唯一匹配的窗口。 |

> **注意**　Rift 启用后会暂停 CapsLock 的大写锁定功能，覆盖 `hidutil` 的 `UserKeyMapping`，正常退出时清空该映射。已有自定义映射的用户请提前保存配置。

## 系统要求

- macOS 13 或更高版本，需辅助功能权限。
- 源码构建需要 Swift 6 和 macOS SDK，无第三方依赖。

## 致谢与许可

Rift 基于 Jimmy Lai 的 [feedthejim/hyperkey](https://github.com/feedthejim/hyperkey) 改造，跨桌面窗口激活参考了 [yabai](https://github.com/koekeishiya/yabai)。

[MIT License](LICENSE)
