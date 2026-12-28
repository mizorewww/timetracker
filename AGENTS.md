# Agent instructions

构建与命令见 [README.md](README.md)。结构和细节以代码与测试为准，不另写设计文档。

做什么、怎么算做完见 [GOALS.md](GOALS.md)，动手前和每次历史压缩后都要全文读一遍。界面审查见 [UI-REVIEW.md](UI-REVIEW.md)。

- 只做 GOALS.md 里有原话依据的东西。没有依据的功能、按钮、预设、设置和文档不要加，先问。
- 界面直接照竞品做，优先用原生组件和成熟库，不要自己发明，不要手写系统已有的样式。
- 实现用 `agy -p --model gemini-4-neon-xhigh`，写代码的代理自己要看截图。验收由另一个子代理按 UI-REVIEW.md 实点。
- 不新写测试，验收靠实点。已有测试保持可编译、可通过。
- 在模拟器和 Mac 的正式 Release 上验收，不用装到 iPhone 真机。用当前的 Xcode 和模拟器，平时只开一台。
- 不新增平台专用代码。
- 同一处反复打补丁，说明组件本身有问题，整个重写。

## Hard guardrails

- **Must** keep `CODE_SIGN_STYLE=Automatic` and team `LT98S43NKA`; never disable signing (`CODE_SIGNING_ALLOWED=NO`, empty team, ad-hoc) to make a build or check pass. The APS entitlement key is `aps-environment`. The one exception is `make nightly`: its IPA is public and unsigned, because development signing would publish device UDIDs. Its Mac app is signed with Developer ID on `main`, and ad hoc for pull requests, which have no secrets.
- **Must** treat user data as safety-critical. Views never write SwiftData; durable writes go through the store-scoped command boundary. Never delete or mutate user data outside an explicit, user-approved command path, and never delete an on-disk store.
- **Must** ship schema changes as a new `VersionedSchema` plus migration stage, with an old-store compatibility test. Published versions keep their shape. `TimeTrackerSchemaV1` is the first UIKit release; older stores are deliberately not readable.
- **Must** pick the LWW winner before filtering tombstones, and only hide (never delete) rows whose parents have not synced yet.
- **Must** keep API keys in the device-only Keychain: not in SwiftData, defaults, exports or logs.
- **Must** add every new `.xcstrings` key to `en`, `zh-Hans` and `zh-Hant` in the same change (`make localization-check`, also the pre-commit hook).
- **Must not** write source-string scan tests.
- **Must** release resources you started (apps, runners, simulators, temporary result bundles) and never stop another agent's.

## Workflow

- Main-app UI is UIKit. SwiftUI is only for widgets, Live Activities and the Watch app.
- FlowDown is a design reference only: it is AGPL-3.0, so never copy its source.
- Test design can use the `axiom-testing` skill (Axiom pi package in `.pi/settings.json`; keep its `--legacy-peer-deps`).
- Get explicit, bounded scope before starting.
- Test behavior at the command/store boundary; don't pin implementation details, copy or layout constants. Async tests wait on conditions, never fixed sleeps; never call a live model in the default suite.
- Default gate: `make test` green. Run `make format` before committing; commit small, verified steps.
- This is a self-use app: prefer simple code, native controls and Apple HIG; don't add abstractions, limits or tests for hypothetical cases.
