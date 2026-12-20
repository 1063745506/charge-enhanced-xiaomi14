# 踩坑记录与发布流程

> 目的：把已经踩过的坑写死，避免重复犯错。新版本发布前先过一遍第一节。

---

## 一、发布新版本 Checklist

1. **改代码**（只改 `pkg/charge-enhanced/` 里的文件）
2. **打包**：`./build.sh <版本> <versionCode>`，例：`./build.sh 3.6.2 38`
   - 自动同步 `module.prop` 与 `update.json` 的版本号并校验一致性
   - 打包前用 `config.default` 覆盖 `config`（发布包不带个人设置）
   - 产物在 `dist/`，打印 sha256
3. **建 Release**：tag 与版本号一致（`v3.6.2`），上传 `dist/` 里的 zip
   - ⚠️ **同名资产不能覆盖**，见坑 1
4. **更新 `update.json`**（main 分支）：version / versionCode / zipUrl / changelog
5. **更新 `CHANGELOG.md`**（main 分支）
6. **验证线上**
   - `curl -L -o /tmp/x.zip <zipUrl>` 返回 200，sha256 与 `dist/` 一致
   - `curl <raw>/update.json` 里 versionCode 是新版本
7. **真机验证**：KSU 检查更新 → 安装 → 重启 → 核对 md5 与发布包一致

---

## 二、踩过的坑

### 1. GitHub 同名资产不能覆盖（最容易反复踩）

- **现象**：网页显示「Updating… / Publishing…」，但 release 里资产大小/sha256 没变。
- **原因**：GitHub 不允许同名上传覆盖已有资产，网页会静默忽略，不报错。
- **做法**：先删旧资产（Assets → Remove → Update release），再传新包。
- **注意**：删完再传的中间窗口内没有包可下，操作要连续。

### 2. 不要急着怪浏览器

- **现象**：Via 里上传后资产没变，一度判断为「Via 不支持文件上传」。
- **真相**：就是同名冲突。用唯一文件名（`tiny.txt`）测试证明上传通道正常。
- **教训**：先做最小对照实验（换文件名 / 换小文件），再归因。

### 3. 手机 DNS 劫持 `github.com`

- **现象**：`ERR_CONNECTION_TIMED_OUT`，但 `api.github.com`、`raw.githubusercontent.com` 正常。
- **原因**：Wi-Fi 的 DNS 把 `github.com` 解析到 `59.155.223.240`（不可达）。
- **做法**：挂 VPN / 换网络。**改 hosts 无效**——Android 走 netd 缓存，不认 `/system/etc/hosts`（shell 和 init 命名空间绑定都试过）。

### 4. OTA 更新覆盖用户配置

- **现象**：v3.6 更新后，用户的「极限快充」预设被重置成默认「均衡」。
- **原因**：`config` 在模块目录里，KSU 安装是整包覆盖。
- **做法**：`config` 改放 `data/config`（v3.6.1 起），守护首次启动自动从 `$M/config` 迁移。`data/` 不会被安装覆盖。

### 5. `build.sh` 的 zipUrl 拼接错误

- **现象**：`.../download/v3.6/charge-enhanced_v3.5_kernelSU.zip`（tag 新、文件名旧）。
- **原因**：`sed` 只替换了 tag 段。
- **做法**：整段 URL 一起替换，见 `build.sh`。

### 6. `dist/` 构建产物进了 git

- **现象**：1MB zip 被提交，仓库变大。
- **做法**：`.gitignore` 加 `csa-v3/dist/`，并 `git rm --cached`。

### 7. `system/vendor/etc` 是死重

- **现象**：包里 104 个表（599KB）挂到 `/vendor/etc`，但 `mi_thermald` 实际读 `/odm/etc` 和 `/data/vendor/thermal/config`；`/vendor/etc` 里根本没有 `thermal-phone.conf`。
- **做法**：删除 `system/`，zip 从 1.0MB 降到 581KB。

### 8. `tables-orig` 是明文，不能用于还原

- **现象**：`tables-orig`（2846B）是明文，运行时目录要的是加密格式（2848B），卸载脚本直接写明文会让引擎解析不了。
- **做法**：卸载时从 `/odm/etc` 拷加密原厂表，`tables-orig` 只作 `/odm` 不可用时的兜底。

### 9. WebUI 数据口径三连

- 温度读失败**不能兜底成 0℃**，否则显示「0℃ + 全力快充」，要输出空值并判「温度失据」。
- 状态**不能只用 history 尾行**（最多滞后 9 秒），守护每轮覆盖写 `data/.state`，页面优先读它。
- 缓冲滑杆的 `pointercancel`（系统手势打断）**不能落盘**，否则会把缓冲起点误写成 0。

### 10. 部署完必须核对

- `md5sum` 真机文件 vs 发布包里的同名文件
- 看日志横幅版本号（v3.6.1 起自动读 `module.prop`）
- 看 `data/.state` 是否在更新

---

## 三、常用验证命令

```bash
# 线上资产
curl -L -o /tmp/x.zip <zipUrl> -w '%{http_code}\n' && sha256sum /tmp/x.zip

# 线上 update.json
curl -s https://raw.githubusercontent.com/1063745506/charge-enhanced-xiaomi14/main/update.json

# 真机文件
adb shell md5sum /data/adb/modules/charge-enhanced/enhanced.sh

# 守护状态
adb shell 'cat /data/adb/modules/charge-enhanced/data/.state; tail -3 /data/adb/modules/charge-enhanced/data/log'
```

---

## 四、账号与网络注意

- 夸克的 GitHub 登录态会掉（本次发布中途掉过一次），**Via 与夸克哪个还登录着就用哪个**；两者都能编辑文本，上传文件优先用当时登录有效的那个。
- 编辑长文件（CHANGELOG）时，网页编辑器有 2000 字输入上限：用剪贴板 + 全选 + 粘贴整篇替换，粘贴前先确认剪贴板字数。
