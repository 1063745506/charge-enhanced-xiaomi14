# 充电增强（小米14 专用）v4.0.8

KernelSU 模块，解决小米14（houji / 23127PN0CC / 骁龙8 Gen3 / HyperOS）亮屏充电慢的问题，保留温度保护。

## 特性

- **Rust 守护（v4.0.8）**：`bin/ce-daemon` 静态编译替代原 sh 守护与表管理，行为与 v3.9.7 等价；`data/config` 的 `CORE=rust|sh` 可一键切换，原版 `enhanced.sh` / `thermal.sh.orig` 保留作回退
- **三套引擎温控表**（2026-12-22）：`thermal.sh` 管理 stock / soft55 / nolimit 三套表并写入 `/data/vendor/thermal/config`（加解密工具 `bin/eclipse` 来自 Eclipse-Thermal，作者 Asphyxia-QAQ/苏疫杆菌），与预设一键联动；守护层负责实时 ccc 档位
- **实时档位守护**：按温度自动降档 ccc 授权，全档不断充；过热线才走 ccl=16 强限流
- **高电量缓冲**：到设定电量（默认 90%）后钳流护电池，不断充
- **过热保护**：≥过热线触发 ccl=16 强限流，降温 3℃ 自动恢复
- **WebUI 管理页**：KernelSU 模块页点 `<>` 打开，实时功率/温度/趋势图/档位/预设/参数设置

## 安装

1. KernelSU 管理器 → 模块 → 从本地安装/选择文件 → 选本仓库 Release 里的 zip
2. 重启
3. KernelSU 模块页 → 充电增强 → `<>` 打开管理页

## 更新

模块已配置 `updateJson`（走 jsDelivr CDN 镜像，规避部分网络对 `raw.githubusercontent.com` 的拦截），KernelSU 管理器会自动检查更新。有新版本时模块页会提示，点一下即可下载安装，**不需要手动刷 zip**。WebUI 的「检查更新」另有 GitHub API / CDN 多级兜底。

### 发布新版本（维护者）

```bash
./review/v39_rust/build.sh     # 编译 Rust 守护 + 11 组 mock sysfs 单测 + 部署到手机
```

- 先同步版本号：`module.prop`、`config` / `config.default` 头注释、`webroot/index.html` 的 `LOCAL_VC` / `LOCAL_VER` 与页脚、`Cargo.toml`、本 README、`CHANGELOG.md`、`update.json`
- 按真机当前状态打包 zip（不含 `data/` 运行数据，`config` 用 `config.default`），上传到新 Release
- 提交 `update.json`（`versionCode` 与 `zipUrl` 指向新 tag），并确认 CDN 镜像已刷新

**注意**：GitHub 网页不允许同名覆盖已有资产。替换同一个 zip 必须先删旧的再传新的，否则会静默失败——网页显示成功，实际文件没变。

## 配置

管理页「参数设置」可改：档位温度、各档电流、高电量缓冲起点/电流、运动快充、轮询间隔。改动约 3 秒生效。

三个预设：极限快充 / 均衡（默认）/ 护电池。

## 注意事项

- 仅适用于小米14（houji，骁龙8 Gen3）。其他机型（如红米 K30 Pro 高通原生架构）不适用
- 温度节点单位不同，脚本已做换算，取三源最大值
- 高电量缓冲是护电池设计；想更快可在设置里调高缓冲电流或关闭缓冲，代价是发热和电池损耗

## 致谢

作者：sinel

第三方来源与依赖：

- 三套引擎温控表的加解密方案、密钥与 `bin/eclipse` 工具来自 Eclipse-Thermal（作者 Asphyxia-QAQ / 苏疫杆菌），仅作内部依赖
- `tables/` 三套表由本机 `/odm/etc` 原厂温控表派生，性能段（CPU/GPU/NPU 等）保持原样，原厂配置版权归设备厂商所有
- `META-INF` 安装器沿用 Magisk / KernelSU 标准模块模板
