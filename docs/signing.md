# 固定签名身份：解决钥匙串反复要求授权

## 现象

每次 `./build-app.sh` + `./install.sh` 之后重新打开应用，读取服务器令牌时会弹系统授权框
（`SecurityAgent`：「chuanyanX 想要使用您存储在钥匙串中的机密信息」）。点掉之后正常，
但下一次重装又来一遍。表现极端时更糟：`SecItemCopyMatching` 在主线程阻塞，日志一条不打，
看起来像启动就卡死了。

## 根因：ad-hoc 签名没有稳定身份

钥匙串项在写入时，把自己所属应用的 **designated requirement（DR）** 记进 ACL；之后每次
读取，系统都拿当前进程的 DR 与 ACL 里记的比一次，匹配就不问，不匹配就问。

ad-hoc 签名（`codesign --sign -`）不带证书，没有可标识的身份，它的 DR 只能退化成二进制
哈希：

```
# 当前安装包（ad-hoc）
# designated => cdhash H"cbf9a5c286b8611047adc55cb2a69905970ee773"
```

代码一改、重新构建，cdhash 就变，DR 跟着变 —— 钥匙串认定「这是另一个应用」，重新询问。
所以这个问题跟应用逻辑无关，是签名方式的问题。

## 方案：本地自签名代码签名证书

`tools/signing/bootstrap-identity.sh` 生成一张自签名证书（`extendedKeyUsage=codeSigning`），
导入一个**独立的钥匙串**，`build-app.sh` 用它签名。签出来的 DR 是：

```
# with "ChuanyanX Local Signing"
designated => identifier "im.yufei.chuanyan" and certificate root = H"b058904e…"
```

只含证书指纹，与二进制内容无关。于是跨构建、跨重装、甚至跨机器（带着同一份 keychain）
都稳定，钥匙串授权可以一直复用。

几点设计取舍：

- **不写进 login 钥匙串**：单独一个 `chuanyanx-signing.keychain-db`，不污染用户主钥匙串；
  卸载时删文件即可，不留残留项。
- **不改全局 keychain 搜索列表**：`codesign --keychain <path>` 显式指定，实验确认不需要
  把 keychain 加进 `security list-keychains`。
- **证书不需要被系统信任**：实测未受信任（`CSSMERR_TP_NOT_TRUSTED`）时
  `codesign --verify --deep --strict` 仍然 `valid on disk` + `satisfies its Designated Requirement`，
  `spctl -a` 也 accepted。钥匙串只比对 DR，不做信任链评估。想彻底消除 Gatekeeper 提示
  可以手工加信任，见下文。
- **密码随机生成并落盘**：只保护这一把私钥，与登录密码无关。丢了用 `--force` 重建，
  代价是重新授权一次。

## 一次性设置

```bash
tools/signing/bootstrap-identity.sh          # 幂等，已存在则直接复用
tools/signing/bootstrap-identity.sh --status # 只看状态
```

之后正常构建安装：

```bash
./build-app.sh                               # 签名行会打印 identity: ChuanyanX Local Signing
./install.sh .build/release/传言.app
```

**首次运行会再弹一次授权**：钥匙串里已有的令牌项，ACL 记录的还是旧 ad-hoc 签名的 cdhash。
点「始终允许」即可 —— 这一次之后就是稳定身份了，以后重装、改代码、重新构建都不再询问。

## 验证

```bash
# 1. 确认用的是固定身份，且 DR 不含 cdhash
codesign -dv "/Applications/传言.app" 2>&1 | grep -E "Authority|Signature"
codesign -d -r- "/Applications/传言.app" 2>&1 | tail -1
#   → designated => identifier "im.yufei.chuanyan" and certificate root = H"…"

# 2. 确认签名完整
codesign --verify --deep --strict "/Applications/传言.app"

# 3. 重建一次再比对 DR（应当一字不差）
codesign -d -r- "/Applications/传言.app" 2>&1 | tail -1 > /tmp/dr-before
./build-app.sh >/dev/null && ./install.sh .build/release/传言.app
codesign -d -r- "/Applications/传言.app" 2>&1 | tail -1 > /tmp/dr-after
diff /tmp/dr-before /tmp/dr-after && echo "DR 稳定"
```

## 可选：让 Gatekeeper 也认可

本地自用不需要。如果这台机器上 spctl 严格、或想把包分发给别人（那本来也该用开发者
证书 + 公证），把证书加进用户信任：

```bash
security add-trusted-cert -r trustRoot \
  -k ~/Library/Keychains/login.keychain-db \
  ~/.local/state/chuanyanx/chuanyanx-signing.cer
```

会弹一次系统授权（改的是安全设置）。撤销：

```bash
security remove-trusted-cert ~/.local/state/chuanyanx/chuanyanx-signing.cer
```

## CI

`.github/workflows/*` 里没有这个钥匙串，`build-app.sh` 会打一行提示并回退到 ad-hoc 签名，
产物行为与以前一致（下载后首次运行钥匙串会问一次）。要在 CI 里也用固定身份，得把
`.p12` 与密码放进 Secrets 并导入临时 keychain —— 对当前发布方式没收益，不做。

## 替代方案：Apple Development 证书

有 Apple ID 的话这是最正规的做法（免费 Personal Team 即可，无需付费账号）：

```bash
security find-identity -v -p codesigning          # 找到 "Apple Development: 你的名字 (TEAMID)"
CHUANYANX_SIGN_IDENTITY="Apple Development: 你的名字 (TEAMID)" ./build-app.sh
```

脚本不用改，签名身份是环境变量覆盖的。区别：

| | 本地自签名 | Apple Development |
|---|---|---|
| 需要 Apple ID | 否 | 是 |
| 证书有效期 | 10 年（脚本可调） | 1 年，到期需重新签 |
| Gatekeeper / 分发 | 不受信任，仅本机 | 受信任（仍需公证才能直接分发） |
| DR 稳定性 | 稳定 | 稳定 |

## 卸载 / 重建

```bash
# 只删身份（应用照常运行，但下次构建回退 ad-hoc）
security delete-keychain ~/Library/Keychains/chuanyanx-signing.keychain-db
rm -f ~/.local/state/chuanyanx/signing-keychain.pass \
      ~/.local/state/chuanyanx/chuanyanx-signing.cer

# 重建（DR 会变，钥匙串需再授权一次）
tools/signing/bootstrap-identity.sh --force
```

## 排错

**`MAC verification failed during PKCS12 import (wrong password?)`**
OpenSSL 3/4 默认用 AES-256 + PBKDF2 导出 p12，macOS 的 `security` 读不了。脚本已强制
`-macalg sha1 -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES`，并对不支持这些参数的
LibreSSL 回退到默认算法。手工导出 p12 时踩到同样的坑，加上这几个参数即可。

**`security find-identity` 显示 `CSSMERR_TP_NOT_TRUSTED`，加 `-v` 就查不到**
正常。自签名证书链不可验证，`-v`（valid identities only）会过滤掉。签名不受影响，
脚本判断存在性时刻意不带 `-v`。

**签名时仍弹一次钥匙串授权**
`security set-key-partition-list` 没生效（重装系统或迁移用户目录后常见）。
`bootstrap-identity.sh` 在复用分支里会补设一次；仍然弹就 `--force` 重建。

**换了机器怎么办**
把 `chuanyanx-signing.keychain-db` 与 `signing-keychain.pass` 一起拷到新机器同一路径，
DR 不变，钥匙串项（如果也迁移了）继续有效。不拷就重建，重新授权一次。
