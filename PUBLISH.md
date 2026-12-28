# 发布到 GitHub 与插件市场

这份文档把「本地能用的插件」变成「别人能搜到、一键安装的插件」的完整流程。按顺序做即可。

> 结论先说：DSH 的插件市场读的是**插件市场索引**，而目前社区里真正有人在用的索引主要两个来源——
> **dsh-market / awesome-dsh-plugin**（你本机装的那个市场，`dshmarket`）和 **dsh.so**。
> 两边都要求：仓库里有 `dsh.bundle` 声明、能 `dsh plugin add` 装上、开源许可、README 有安装说明。

---

## 0. 确认 GitHub 用户名

仓库里的链接已经写成 `zrrrrrrr77`（package.json 的 author / homepage / repository / bugs，README 的安装命令）。
如果你的 GitHub 用户名不是这个，把 `zrrrrrrr77` 全部替换掉即可：

```powershell
cd .dsh-plugins\dsh-print-screen
# 把 zrrrrrrr77 换成你的 GitHub 用户名
(Get-ChildItem -Recurse -File -Include package.json,README.md,PUBLISH.md,LICENSE |
  ForEach-Object { (Get-Content $_.FullName -Raw).Replace('zrrrrrrr77', '你的用户名') | Set-Content $_.FullName -NoNewline -Encoding utf8 })
```

## 1. 决定 npm 包名（重要）

`dsh-print-screen` 这个**包名在 npm 上已经被别人占了**（占了 `0.0.1` 占位版），所以不能直接发布同名包。二选一：

**A. 用作用域包（推荐，零风险）** — 改成 `@你的npm用户名/dsh-print-screen`：

1. `package.json` → `"name": "@zhang3/dsh-print-screen"`
2. `cordis.patch.yml` → `name: '@zhang3/dsh-print-screen'`
3. README 里所有 `dsh plugin ... add dsh-print-screen` → `add @zhang3/dsh-print-screen`
4. 如果本机 profile 也用这个插件（见第 6 节），profile 的依赖键与 patch 行要跟着改

**B. 换个没人用的短名字** — 例如 `dsh-wechat-snip`、`dsh-composer-snip`（发布前到
`https://registry.npmjs.org/<名字>` 确认返回 404 才叫没人用），同样要改上面 3 处。

**C. 不发 npm** — 完全可行：市场条目可以只给 GitHub 安装方式，只是少了「预构建安装」和 npm 下载量。
如果连 GitHub 源码都不方便构建，可以做 `tarball:`（见第 5 节）。

> 改名后本机那份已装插件会失效（profile 里按名字解析），改完 package.json 记得同步 profile
> 的 `dependencies` 键、`node_modules` 的 Junction 名和 `cordis.patch.yml` 里那行 `name`。

## 2. 建 GitHub 仓库

- 仓库名建议就用 `dsh-print-screen`（或与你 npm 包名一致），**仓库名/包名只允许** `^[a-z0-9]+(-[a-z0-9]+)*$`。
- 把这个目录整个推上去（`index.js` / `client.js` / `helper.ps1` / `cordis.patch.yml` / `package.json` / `README.md` / `LICENSE`）。
- 给仓库加 topic：**`dsh-plugin`**（dsh.so 会自动索引带该 topic 的仓库）。
- 发布一个 GitHub Release / tag：`v0.3.1`（市场条目里的 `publishTimestamp` 与更新检查都用得到）。

```powershell
cd .dsh-plugins\dsh-print-screen
git init
git add -A
git commit -m "feat: WeChat-style screen snip for the DSH composer"
git branch -M main
git remote add origin https://github.com/zrrrrrrr77/dsh-print-screen.git
git push -u origin main
git tag v0.3.1
git push origin v0.3.1
```

⚠️ awesome-dsh-plugin 要求**仓库创建满 1 天**才收（CI 自动查）。刚建的仓库今天先做其它步骤。

## 3. 发布到 npm（可选但推荐）

```powershell
cd .dsh-plugins\dsh-print-screen
npm login
npm publish --access public   # 作用域包必须带 --access public
```

发布前自查：

- `package.json` 的 `name` / `version` / `repository` 正确（`repository` 必须指回这个 GitHub 仓库，市场靠它把包和仓库对上）。
- `files` 里包含 `index.js`、`client.js`、`helper.ps1`、`cordis.patch.yml`。
- `dsh.bundle.patch` 与 `cordis.patch.yml` 都存在（**这是能不能 `dsh plugin add` 的关键**；只写 `dsh.client` 会被市场拒收）。
- `engines.dsh` 与实际兼容版本一致。

## 4. 验证安装（用一次性 profile，别拿日常 profile 试）

```powershell
dsh plugin --profile verify add dsh-print-screen          # npm
# 或
dsh plugin --profile verify add github:zrrrrrrr77/dsh-print-screen
dsh web --profile verify          # 打开后确认剪刀按钮出现、能截图、能插入
```

装完检查 profile 目录：`~/.dsh/profiles/verify/package.json` 里应出现该依赖，
`dsh.profile.bundles` 里应出现同名组合包，说明 bundle patch 生效了。

## 5. 进市场（两处，可以都做）

### 5.1 dsh-market（你本机装的那个，社区最常用）

它的目录来自 **awesome-dsh-plugin** 仓库，不是 PR 到市场本身。做法是给
[awesome-dsh-plugin/awesome-dsh-plugin](https://github.com/awesome-dsh-plugin/awesome-dsh-plugin)
提一个**只加一个文件**的 PR：

`data/plugins/zrrrrrrr77__dsh-print-screen.yml`

```yaml
url: https://github.com/zrrrrrrr77/dsh-print-screen
name: zrrrrrrr77/dsh-print-screen
category: ui
description:
  en: Adds a scissors button to the composer. It freezes the whole desktop, lets you drag a region, and inserts the crop into the prompt as an image attachment. Windows only.
  zh: 在输入框旁加一个剪刀按钮：冻结整个桌面，拖框选取区域，松手后把该区域作为图片附件插入提示词框。仅 Windows。
# 可选：GitHub 托管的方形位图（png/jpg/webp），约 96px 显示；不写就用作者头像
# icon: https://raw.githubusercontent.com/zrrrrrrr77/dsh-print-screen/main/assets/icon-180.png
```

- 分类用 `ui`（输入框 UI）最贴切；不用纠结，选错维护者会改。
- 描述里不要写营销词，写的功能必须真的存在（维护者会对着代码核）。
- 想放截图：在你自己的仓库根放 `screenshots.json`（1–8 张图，路径相对该文件），
  市场详情页会自动展示；不放就从 README 里抽取。
- CI 会检查：`dsh.bundle` 声明、仓库年龄 ≥ 1 天、YAML 格式、README 能否重新生成。
- 合并后网站（awesome-dsh-plugin.com）与市场会自动重建，通常一天内可搜到。

### 5.2 dsh.so（全量目录 + 安全扫描）

打开 <https://www.dsh.so/zh/submit/>，粘贴仓库地址或 npm 包名 → 检查器自动校验并跑安全扫描 →
「提交到 dsh.so」。之后：

- 站点会有你的插件页（Declared 兼容性，不会谎称「已验证」）。
- 通过安装验证且安全档为低风险的条目，才会进 `https://cdn.dsh.so/market/index.json`
  —— 也就是 DSH「插件 → 发现 → 索引源」里那个官方市场索引。
- 想让它出现在用户默认的「发现」页，把 `https://cdn.dsh.so/market/index.json` 加进索引源即可（用户的动作）。

> 安全扫描会读源码。本插件会调用 `powershell.exe -ExecutionPolicy Bypass -File helper.ps1`，
> 这类「起 shell」的写法可能被标成 warning（不是 critical）。README 里已经把「脚本随包、无网络请求、
> 只截屏写临时文件」写清楚，被人工复核时直接引用。

## 6. 本机已经装好的那份怎么继续用

本机 `~/.dsh/profiles/desktop` 里目前是**手写 patch 行**（`id: screenshot`, `name: dsh-print-screen`）。
发布用的 `cordis.patch.yml` 只在该包被选为**组合包**时生效，两者等价、不会叠加。三种处理方式：

1. **保持现状**（最省事）：本地继续用手写行；仓库里的 bundle patch 只服务其他用户。
2. **改成组合包**：profile 的 `dsh.profile.bundles` 加 `dsh-print-screen`，并删掉手写的 insert 行。
   可以先在一次性 profile 里验证通过再动日常 profile。
3. **改名后**（第 1 节 A/B）：依赖键、Junction 名、patch 行、bundle 列表四处都要跟着改，改完完全重启 DSH。

## 7. 以后发版

```powershell
npm version patch      # 或 minor/major
git push --follow-tags
npm publish --access public
```

市场会按 npm 最新版本或 GitHub commit 判断更新；条目 URL 不变，不用重新提交 PR。

## 8. 常见被拒原因（对照自查）

- 只声明 `dsh.client`，没有 `dsh.bundle` → 装不上（本仓库已修好）。
- 仓库创建不到 1 天。
- 占位仓库 / 空壳 / 纯 README。
- 描述夸大或与代码不符。
- 没加 `dsh-plugin` topic。
- 手工改生成的 README（要改 `data/plugins/*.yml`）。
- 一个 PR 塞超过 3 条。
