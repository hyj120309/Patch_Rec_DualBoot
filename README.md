# Dualboot for Android

通过修补 recovery 镜像实现 Android 双系统启动。

本项目面向 **SAR（System-as-root）设备**，不针对特定设备。目前只在 **Android 9 SAR NonAB** 设备上测试过。不同 Android 版本、分区布局、文件系统和 SELinux 策略可能需要额外适配，不能保证直接兼容。

## 工作原理

修补后的 recovery 会使用一个启动包装器替代原始 `init`：

1. 挂载 `proc`、`sysfs`、`devtmpfs` 等基础虚拟文件系统。
2. 根据 `/sys/class/block` 创建分区设备节点和 `by-name` 符号链接。
3. 挂载真实的 `userdata` 分区，从 `/data/dualboot` 读取第二系统镜像。
4. 将 `system.img` 和 `data.img` 绑定到 loop 设备。
5. 挂载 `system.img` 作为新的根文件系统。
6. 临时修改共享 `vendor` 分区中的 `fstab`，让第二系统使用 `data.img`。
7. 根据需要向 `vendor_sepolicy.cil` 注入 loop 镜像所需的 SELinux 规则。
8. 使用 `switch_root` 切换到第二系统，并执行其中的 Android `init`。

启动失败时，包装器会尝试清理挂载并执行原始 recovery `init`，回退行为仍取决于设备和失败发生的阶段。

## 文件说明

```text
common/
├── dualboot.conf             # 设备和镜像配置
├── init_wrapper.S            # init 包装器源码
├── init_wrapper              # ARM64 静态 init 包装器
├── init_wrapper.sh           # 双系统启动主脚本
├── patch_twrp_magisk.sh      # 使用 magiskboot 修补 recovery 镜像
├── magiskboot                # x86-64 主机端 magiskboot
├── magiskboot_arm64          # ARM64 版本工具
├── switch_root               # ARM64 静态 switch_root
├── busybox-armv7l            # 备用 32 位 ARM busybox
└── switch_root_files
    ├── switch_root_binary    # 由AI编写的Switch_root程序，编译为arm64 elf
    └── busybox-armv7l        # busybox,arm32
└── magisk/
    ├── config.sh             # Magisk 模块配置
    ├── module.prop           # Magisk 模块信息
    ├── post-fs-data.sh       # 还原 vendor 修改
    └── restore-vendor.zip    # 可直接安装的 Magisk 模块
```

## 配置

修补前编辑 `dualboot.conf`：

```sh
DEVICE_CODENAME=ud710_21c10
DUALBOOT_DIR=/data/dualboot
SYSTEM_IMG=system.img
DATA_IMG=data.img
DATA_IMG_SIZE=64G
```

`DEVICE_CODENAME` 必须与设备上的 `/vendor/etc/fstab.<设备代号>` 文件名一致。`DATA_IMG_SIZE` 只在 `data.img` 不存在时用于创建镜像，请根据可用存储空间设置。

同时检查 `magisk/config.sh` 中的 `DEVICE_CODENAME`，确保它与上面的配置一致。  

目录下的switch_root是由AI写的，是arm64 elf程序，如果你是arm32可以把switch_root替换为switch_root_files里的busybox  

理论上你还需要解密data，否则recovery可能无法在init挂载它，至少目前本项目没有处理加密的data

## 修补 Recovery

在项目根目录执行，或者将路径替换为实际位置：

```bash
common/patch_twrp_magisk.sh \
    twrp/TWRP-ud710_21c10-iFlyC8.img \
    twrp/TWRP-dualboot.img
```

脚本要求输入和输出两个参数。它会：

- 使用 `common/magiskboot` 解包 recovery 镜像；
- 将 ramdisk 中的 `system/bin/init` 重命名为 `init.real`；
- 注入 `init_wrapper`、`init_wrapper.sh` 和 `dualboot.conf`；
- 如果 ramdisk 中没有 `switch_root`，自动注入 ARM64 `switch_root`，或使用备用 busybox；
- 重新打包生成输出镜像。

所需主机环境包括 Bash、`mktemp`、`cp`、`stat` 等常用工具。`magiskboot` 是 x86-64 主机工具，不要在主机上直接运行 ARM64 的 `magiskboot_arm64`。

生成镜像后，先确认设备对应的 recovery 分区和刷写方式，再刷入修补后的镜像。请保留原始 recovery 镜像，以便出现问题时恢复。

## 准备第二系统

在真实系统的 `/data` 分区中创建目录并放置第二系统镜像：

```text
/data/dualboot/system.img
```

`data.img` 不存在时，启动脚本会按 `DATA_IMG_SIZE` 自动创建并格式化为 ext4。也可以提前准备好自己的 `data.img`。

启动第二系统后，在第二系统中安装：

```text
common/magisk/restore-vendor.zip
```

该模块会在第二系统的 `post-fs-data` 阶段还原共享 `vendor` 分区中的：

- `/vendor/etc/fstab.<DEVICE_CODENAME>`；
- `/vendor/etc/selinux/vendor_sepolicy.cil`。

这样下一次启动主系统时，可以撤销双系统启动过程中留下的修改。

## 日志与故障排查

启动日志写入 kmsg,使用dmesg查看即可

重点检查以下内容：

- `userdata` 的设备节点是否创建成功；
- `/data` 是否成功挂载；
- `system.img` 和 `data.img` 是否存在；
- loop 设备是否绑定成功；
- `vendor`、fstab 和 SELinux 文件是否成功修改；
- `system.img` 中是否存在 `/system/bin/init` 或 `/init`；
- `switch_root` 是否执行成功。

## 限制与风险

- 目前只在 Android 9 SAR NonAB 上测试过，项目不承诺支持 AB、非 SAR 或其他 Android 版本。
- 当前实现默认进入双系统流程，不再通过音量键选择是否启动双系统。
- 启动过程中会以读写方式操作真实 `vendor` 分区，并修改 fstab 和 SELinux policy。断电、强制重启或脚本异常可能导致系统无法启动。
- 注入的 SELinux CIL 规则目前仅确认适用于 SPRD 平台。尚未验证其他 SoC 平台的策略兼容性，也无法排除启动失败、SELinux 拒绝或其他副作用。
- `system.img` 的文件系统、第二系统的挂载布局、设备内核的 loop 和 `switch_root` 支持都必须匹配。
- 需要确认设备支持在启动早期访问 `/data`，并允许 recovery 创建 loop 设备和挂载文件系统。
- 刷写前必须备份原始 recovery、vendor 和重要数据。项目当前仍属于实验性质，未提供跨设备的自动适配。

## 状态

这是一个通用 SAR 双系统启动的实验项目。使用前应先检查脚本中的设备代号、分区名称、镜像格式和 SELinux 策略是否与目标设备一致；非 SPRD 平台尤其需要先评估或调整 SELinux 注入规则。

## 另一个问题

这README大部分是AI写的，出毛病别笑我哈，等我有时间就检查一下，上课去了 byebye 兄弟们
