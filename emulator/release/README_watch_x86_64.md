# Oniro Watch Emulator Image

This archive contains the QEMU image files required to run the Oniro Watch
Emulator: OpenHarmony 7.0 (emulator_watch_x86_64) as a round 466x466 watch with
a crown, and with a watch interface of its own.

It needs an x86_64 CPU with AVX2 and hardware virtualisation, and about 9 GB of
free disk space.

## QEMU Installation

The emulator requires **QEMU** (`qemu-system-x86_64`) to be installed on your
system.

- Debian/Ubuntu: `sudo apt install qemu-system-x86 qemu-system-gui qemu-system-modules-opengl`
- macOS (Homebrew): `brew install qemu`
- Windows and others: [https://www.qemu.org/download/](https://www.qemu.org/download/)

On Linux the emulator uses KVM: `/dev/kvm` must exist and your user must be in
the `kvm` group.

## Running the Emulator

```bash
./run.sh                 # the watch; closing it stops the emulator
./run.sh --help          # memory, CPUs, ports, display, audio
```

On Windows, enable Hyper-V and start `.\run.bat` (needs Git Bash or MSYS2).

The watch is a window of its own: drag the strap or the case to move it. On
systems that its program does not support, such as macOS, the same watch opens
in a browser. `--display browser` asks for that, `--display gtk` for the plain
QEMU window.

The first boot takes about a minute while the system installs its apps.

## Using the Watch

| Input | Watch |
|---|---|
| Drag on the screen | Swipe: up notifications, down quick settings, right Today, left cards |
| Scroll wheel, or drag the crown up and down | Turn the crown |
| Click the crown, middle button, or Home key | Press the crown: app list, or back to the face |
| Click the lower button, right button, or Esc | Back |
| Toolbar | Close, minimise, power, volume, screenshot (Pictures folder), size |
| Long press on the face | Choose a face |

The device type is `wearable`: an app that supports it gets its watch layout
and resources. Apps made for phones keep their phone layout, also most of the
bundled ones, and are partly unreadable on the round screen. `run.sh --wifi`
gives the watch a WLAN device, but there is no page to join a network yet.

## Connecting to the Emulator with HDC

Once the emulator is running, you can connect to it using **HDC**:

```bash
hdc tconn 127.0.0.1:55555
```

> **Note:**
> `hdc` is included in the OpenHarmony SDK toolchain.

To start again from a clean state, restore `userdata.img` from this archive.

## Rebuilding the Images

To reproduce or modify the emulator images, follow the build instructions provided in the [Oniro Board Support Packages repository](https://github.com/eclipse-oniro4openharmony/device_board_oniro).

## License

This project is licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).
You may obtain a copy of the License at:

```
http://www.apache.org/licenses/LICENSE-2.0
```

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and limitations under the License.
