# Which running virtual machines Tartelet counts

`tartelet capacity`, `layout check`, `layout plan`, `layout size` and every capacity check before a start count the virtual machines running on this Mac, whichever tool runs them.

Tartelet only reads: the process list, the files a guest's process holds open, and the guest's own settings file. It never starts, stops or asks another tool's guest, and never runs another tool's command line. A stopped or suspended guest, a manager window and a background service are not counted.

## Counted

| Tool | Recognised by | Sized from |
|---|---|---|
| Tart | `tart run` | `tart get` |
| Lume, and other tools on Apple Virtualization that keep a `config.json` | The Virtualization process and its disk | `config.json` |
| Lima and Colima | The Virtualization process, or QEMU | `lima.yaml`, or QEMU's options |
| Launchers that keep a `vm.json` | The Virtualization process and its disk | `vm.json` |
| QEMU, also under an app's own name | QEMU's executable or `-accel` options | `-smp` and `-m` |
| Parallels Desktop, Linux and Windows | `prl_vm_app` | `config.pvs` in the VM folder |
| Parallels Desktop, macOS | The Virtualization process and its disk | `config.pvs` in the VM folder |
| VMware Fusion | `vmware-vmx` | The `.vmx` file |
| VirtualBox | `VirtualBoxVM` or `VBoxHeadless` with `--startvm` | The `.vbox` file |
| krunkit (also under Podman or Lima) | `krunkit` | `--cpus` and `--memory` |
| vfkit (also under Podman) | The Virtualization process and its disk | vfkit's `--cpus` and `--memory` |
| UTM | QEMU's options, or the Virtualization process | QEMU's options, or `config.plist` |
| OrbStack | `OrbStack Helper vmgr` | `~/.orbstack/vmconfig.json`, once both limits are set |

A virtual machine's memory counts as its configured size, even when the tool gives some of it back to macOS while the guest is idle.

A guest's settings file is read where the tool keeps it. When that is inside another app's container, as it can be for UTM, macOS may ask whether Tartelet may read it; refused, the guest is noticed but not sized.

## Noticed, but not sized

A running guest Tartelet recognises and cannot size is never taken for zero: the running guests become unknown, and nothing new starts until it stops. `tartelet capacity` says which process in `guestsUnknownReason`.

| Guest | Why |
|---|---|
| Docker Desktop | Its limits are kept in its own app container, which macOS guards with a permission prompt |
| OrbStack without saved limits | Set the CPU and memory limits in OrbStack's settings and it is counted |
| Any other tool on Apple Virtualization whose files Tartelet does not read, such as VirtualBuddy or Apple's `container` | No size Tartelet knows how to read |
| A guest of any listed tool whose settings file is missing, unreadable or another user's | The size cannot be read |

## Not counted

| Guest | Why |
|---|---|
| Docker Desktop's VMM from version 4.86 | Its process has not been identified. Versions 4.35 to 4.85 run `com.docker.krun`, which is noticed |
| Any other tool that runs guests on Apple's Hypervisor framework and is not listed above | Nothing in the process list says it is a virtual machine |

The Simulator is not a virtual machine.

## macOS seats

Apple's [macOS licence](https://www.apple.com/legal/sla/) allows up to two additional instances of macOS in virtual environments on a Mac, whichever tool runs them, and Apple's Virtualization framework refuses to start a macOS guest past its limit. On Apple silicon the macOS guests of the tools above run on that framework. Linux and Windows guests take no seat.

## How far each reader has been proved

The Parallels reader for Linux and Windows guests has been checked against a real suspended guest's files and against its own log, but not against a running guest. The Parallels macOS, VMware Fusion, VirtualBox, krunkit, vfkit, UTM, OrbStack and Docker readers follow the tools' published formats and have been tested against recorded or constructed process lists and files only. If one of them reports a guest wrongly, `tartelet capacity` shows what was read in `runningGuests`.
