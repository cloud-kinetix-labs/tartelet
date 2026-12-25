# Which running virtual machines Tartelet counts

`tartelet capacity`, `layout check`, `layout plan`, `layout size` and every capacity check before a start count the virtual machines running on this Mac, whichever tool runs them.

Tartelet only reads: the process list, the files a guest's process holds open, and the guest's own settings file. It never starts, stops or asks another tool's guest, and never runs another tool's command line. A stopped or suspended guest, a manager window and a background service are not counted.

A process counts as a tool's only when macOS says it runs that program. A command that merely names one, such as one reading `logs/vmware-vmx`, is not a guest.

## Counted

| Tool | Recognised by | Sized from |
|---|---|---|
| Tart | `tart run` | `tart get` |
| Lume, and other tools on Apple Virtualization that keep a `config.json` | The Virtualization process and its disk | `config.json` |
| Lima and Colima | The Virtualization process, or QEMU | `lima.yaml` (`os: Darwin` is macOS, also quoted, commented, tagged or anchored on that line; `FreeBSD` and `Windows` are neither macOS nor Linux; anything else there is Linux), or QEMU's options |
| Launchers that keep a `vm.json` | The Virtualization process and its disk | `vm.json` |
| QEMU, also under an app's own name | QEMU's executable or `-accel` options | `-smp` and `-m` |
| Parallels Desktop, Linux and Windows | `prl_vm_app` | `config.pvs` in the VM folder |
| Parallels Desktop, macOS | The Virtualization process and its disk | `config.pvs` in the VM folder |
| VMware Fusion | `vmware-vmx` | The `.vmx` file |
| VirtualBox | `VirtualBoxVM` or `VBoxHeadless` with `--startvm`, `-startvm` or `-s` | The `.vbox` file |
| krunkit (also under Podman or Lima) | `krunkit` | `--cpus` and `--memory` |
| vfkit (also under Podman) | The Virtualization process and its disk | vfkit's `--cpus` and `--memory` |
| UTM | QEMU's options, or the Virtualization process | QEMU's options, or `config.plist` |
| OrbStack | `OrbStack Helper vmgr` | `~/.orbstack/vmconfig.json`, once both limits are set |

A virtual machine's memory counts as its configured size, even when the tool gives some of it back to macOS while the guest is idle.

Tartelet reads no settings file where the read could raise a macOS privacy prompt:

- Nothing inside another app's container (`~/Library/Containers` or `~/Library/Group Containers`), where Docker Desktop and UTM keep their guests by default.
- For Parallels, VMware Fusion, VirtualBox, UTM and OrbStack, nothing in Desktop, Documents, Downloads, iCloud Drive or another cloud storage folder either.

Such a guest is noticed but not sized. Move it elsewhere, such as a folder of your own in your home folder, and it is counted. The `config.json`, `lima.yaml` and `vm.json` of other tools are still read outside app containers, as before. A guest on an external or network disk is read, and macOS may ask about that disk.

## Noticed, but not sized

A running guest Tartelet recognises and cannot size is never taken for zero: the running guests become unknown, and nothing new starts until it stops. `tartelet capacity` says which process in `guestsUnknownReason`.

| Guest | Why |
|---|---|
| Docker Desktop | Its limits are kept in its own app container, which macOS guards with a permission prompt |
| UTM's Apple backend, with the guest in UTM's own container | For the same reason. UTM's QEMU guests are counted from their options wherever they are kept |
| A guest whose settings are in a folder listed above | Reading them could raise a prompt |
| OrbStack without saved limits | Set the CPU and memory limits in OrbStack's settings and it is counted |
| Any other tool on Apple Virtualization whose files Tartelet does not read, such as VirtualBuddy or Apple's `container` | No size Tartelet knows how to read |
| A guest of any listed tool whose settings file is missing, unreadable or another user's | The size cannot be read |
| An Apple Virtualization guest whose system nothing tells: a vfkit, Parallels or UTM guest that names none Tartelet knows | It might be macOS, and take a seat |

## Not counted

| Guest | Why |
|---|---|
| Docker Desktop's VMM from version 4.86 | Its process has not been identified. Versions 4.35 to 4.85 run `com.docker.krun`, which is noticed |
| Any other tool that runs guests on Apple's Hypervisor framework and is not listed above | Nothing in the process list says it is a virtual machine |

The Simulator is not a virtual machine.

## macOS seats

Apple's [macOS licence](https://www.apple.com/legal/sla/) allows up to two additional instances of macOS in virtual environments on a Mac, whichever tool runs them, and Apple's Virtualization framework refuses to start a macOS guest past its limit. On Apple silicon the macOS guests of the tools above run on that framework. Linux and Windows guests take no seat.

A system is read from what the tool says. The exception is Lima, where a guest whose `os` line names no other system is Linux, Lima's default. A guest of a hypervisor of its own that does not tell, such as one under krunkit, is shown as `other`; it cannot be macOS. So is a vfkit guest that boots with EFI.

`layout check` and `layout plan` show a launcher VM and the guest it runs once. A running macOS guest keeps its own row, and its seat, unless that launcher VM's row holds a seat itself.

## How far each reader has been proved

The Parallels reader has been checked beside a running Linux guest on a Mac. The Parallels macOS and Windows, VMware Fusion, VirtualBox, krunkit, vfkit, UTM, OrbStack and Docker readers follow the tools' published formats and have been tested against recorded or constructed process lists and files only. If one of them reports a guest wrongly, `tartelet capacity` shows what was read in `runningGuests`.
