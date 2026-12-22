# T01 [P0]：修复 Wi-Fi 传书 Socket fd 复用竞态与大文件上传稳定性

- **优先级**：P0（并发安全与核心传书可靠性）
- **状态**：OPEN
- **目标文件**：`ios9-native/Sources/WDWiFiTransferServer.m`

## 1. 问题描述与源码依据

1. **监听 socket 跨线程 `close` 存在 POSIX fd 复用竞态**（`WDWiFiTransferServer.m` L208–213, L298–310）：
   - `cancel` 在主线程持有 `@synchronized (self)` 直接调用 `close(_listener)` 并置 `-1`。
   - `run:` 线程在锁外持有局部拷贝 `listener`，并对其调用 `poll(&waiting, 1, 250)` 与 `accept()`。若主线程 `close(_listener)` 后、工作线程进入 `poll/accept` 前，进程内其他子系统（如 SQLite / 文件 IO）复用了相同 fd 号，会导致操作到无关描述符。
2. **大文件上传易因 5 秒 `SO_RCVTIMEO` 抖动中断**（L235–247, L255）：
   - 单个上传支持最高 256 MiB、总超时 180 秒，但 `serve:` 固定设置 `SO_RCVTIMEO = 5s`。家庭 Wi-Fi 短暂卡顿即导致 `recv` 返回 `-1 (EAGAIN)`，中断传输并错误回发 `400 Bad Request`。
3. **系统调用缺少 `EINTR` 重试**（L140, L237, L242, L264）：
   - `WDSend`、`recv`、`write` 遇到 `EINTR` 直接失败退出。
4. **单连接串行 `accept` 易被浏览器空闲预连接阻塞**（L297–320）：
   - 现代浏览器常开启空闲 TCP 预连接，无数据时会在 `serve:` 中卡满 5 秒才释放监听循环。
5. **超长请求头静默断连**（L263–294）：
   - 请求头超过 `WDHeaderCap`（8192 字节）时直接返回，未回写 `431 Request Header Fields Too Large` / `400 Bad Request`。

## 2. 改造方案

1. **消除 `_listener` fd 竞态**：
   - 为 `WDTransferSession` 增加一对唤醒管道 `int _wakePipe[2]`（`O_NONBLOCK`）或仅在 `cancel` 中标记 `_cancelled = YES` + 向 `_wakePipe[1]` 写 1 字节并 `shutdown(_client, SHUT_RDWR)`；
   - `run:` 线程用 `poll` 同时监听 `{_listener, _wakePipe[0]}`；
   - **所有 `_listener`、`_client`、`_wakePipe` 的 `close()` 统一收敛到 `run:` 线程退出前执行**（若 `open` 失败未启动 `run:`，则在 `open` 内部清理）。
2. **改进读写超时与 `EINTR` 处理**：
   - 封装 `EINTR` 安全重试循环用于 `send`、`recv`、`write`；
   - 阶段化设置超时：读取 HTTP 请求头阶段保留较短超时（如 3–5 秒，快速淘汰浏览器空闲预连接）；进入 `receiveFile:` 正文流阶段后将 `SO_RCVTIMEO` 提升至 15–20 秒（同时保留总截止时间 `deadline = WDNow() + 180` 与定时检查 `_cancelled`）。
3. **规范化错误响应**：
   - 请求头填满 `WDHeaderCap` 仍未找到 `\r\n\r\n` 时，显式返回 `431 Request Header Fields Too Large`（或 `400 Bad Request`）后关闭连接；
   - 在 `receiveFile:` 超时或主动取消时不误发 `400`（如已中断或写失败直接关闭）。

## 3. 边界条件与安全约束

- 严格保留现有安全基线：仅绑定 `en0` 私有 IPv4、常量时间 `WDSameBytes` 校验 `X-WD-Key`、校验 `Host`/`Origin`、单次 256 MiB / 总预算 512 MiB / 最多 10 文件 / 10 分钟自动过期。
- 确保无任何 fd 泄漏（`open` 失败、`startWithError:` 失败、后台切出 `stop`、自然超时退出、快速连续开关切换）。
- 严禁使用 iOS 10+ API。

## 4. 验收标准

- [ ] `WDWiFiTransferServer.m` 中主线程不再直接 `close(_listener)`，所有活跃会话 fd 仅由单一所有者关闭。
- [ ] `WDSend`、`recv`、`write` 均正确处理 `EINTR`。
- [ ] 请求头读取与大文件流传输使用分级超时，超长请求头有明确 HTTP 状态码响应。
- [ ] 通过 `node scripts/smoke-guard.mjs` 与 `node scripts/audit-ios9-deb.mjs --source-only --report ...`。
- [ ] 云端 `ios9-native.yml` 交叉编译与二进制五项静态审计全绿。
