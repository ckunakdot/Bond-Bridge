# Bond Bridge for Control4

A DriverWorks driver suite that integrates the Bond Bridge and Bridge Pro into Control4 over the Bond local HTTP API, with real-time state feedback via Bond Push (BPUP). Built for RF-controlled ceiling fans, shades, fireplaces, heaters, lights, generic on/off devices, and Sidekick keypads.

The suite uses a gateway-plus-children architecture: one gateway driver talks to the Bond Bridge and handles all discovery, HTTP, and push; lightweight child drivers each represent a single Bond device or keypad and bind to the gateway.

##
![Version](https://img.shields.io/badge/version-1.0-blue)
  <img src="https://img.shields.io/badge/Control4-OS%203.x.x-red" alt="Control4 OS 3.x.x">
  <img src="https://img.shields.io/badge/Control4-OS%204.x-blue" alt="Control4 OS 4.x">
  <a href="https://www.buymeacoffee.com/ckunakdot" target="_blank"><img src="https://www.buymeacoffee.com/assets/img/custom_images/orange_img.png" alt="Buy Me A Coffee" style="height: 41px !important;width: 174px !important;box-shadow: 0px 3px 2px 0px rgba(190, 190, 190, 0.5) !important;-webkit-box-shadow: 0px 3px 2px 0px rgba(190, 190, 190, 0.5) !important;" ></a>
  
## Highlights

- Local control only. No cloud dependency; all traffic is on your LAN to the Bridge.
- Real-time feedback via BPUP. Physical remotes, keypads, the Bond app, and other controllers all reflect in Control4 near-instantly.
- Automatic discovery. The gateway enumerates devices, groups, and Sidekick keypads and serves them to the child drivers as dropdowns.
- Generic action routing. The gateway routes any Bond action, so new device types need no gateway changes.
- Native keypad proxy. Sidekick keypads register as real Control4 keypads with per-button programming and bindable button links.
- Self-tuning polling. When BPUP push is live, the safety-net poll backs off automatically and restores itself if push drops.

## Components

| Driver | Version | Proxy | Represents |
|--------|---------|-------|------------|
| bond_bridge | 1 | combo (gateway) | Bond Bridge / Bridge Pro |
| bond_shade | 1 | blind | Shade / blind / awning |
| bond_fan | 1 | fan | Ceiling fan |
| bond_light | 1 | light | Light / dimmer |
| bond_keypad | 1 | keypad | Sidekick keypad |
| bond_fireplace | 1 | light (dimmer) | Fireplace (flame power + level) |
| bond_heater | 1 | light (dimmer) | Heater (power + heat level + timer) |
| bond_generic | 1 | light (switch) | Simple on/off device |

## Requirements

- A Bond Bridge or Bridge Pro on the same network as the Control4 controller.
- The Bridge's local API token. Obtain it from the Bond Home app (Bridge settings) or via Get Token within ten minutes of a power cycle.
- Control4 OS3 or later.

## Installation

1. Add each `.c4z` to Composer via Driver menu > Add Driver, or drop the files into your Composer driver directory.
2. Add the Bond Bridge (gateway) driver to a room or the appropriate location.
3. Add the child drivers you need (shade, fan, keypad, and so on).

## Configuration

### 1. Gateway

Add the Bond Bridge driver and set:

- IP Address: the Bridge's IP or hostname.
- Bond Token: the local API token.
- Poll Interval (s): the safety-net poll cadence. Default 5. When BPUP push is online this automatically backs off to 60s; set 0 to disable polling entirely.

Once the IP and token are set the gateway fetches firmware info, opens the BPUP push connection, and runs discovery. Discovered device and keypad counts appear in the gateway properties. Use Print Device Table (driver action) to log all discovered device IDs, types, and available actions.

### 2. Child devices

Each child driver auto-binds to the gateway over the BOND_DEVICE connection. After binding:

1. Open the child's properties. The Bond Device dropdown is populated by the gateway.
2. Select the device you want this child to control. The Bond Device ID field fills in automatically.
3. The child registers with the gateway and begins reflecting state.

If a dropdown is empty, use Refresh Device List on the child, or confirm the gateway completed discovery. You can also paste a device ID directly into Bond Device ID (from the gateway's Print Device Table).

### 3. Keypads

Sidekick keypads are discovered as Bond Sidekicks and represented as native Control4 keypads:

- Select the keypad from the dropdown, same as any child.
- Buttons register automatically and appear for programming in Composer.
- Each button exposes push, click, double-click, and hold actions, plus bindable button links for driving loads.
- Button presses arrive over the BPUP keystream in real time; the HTTP poll is not used for presses.

## How it works

### Architecture

The gateway holds the connection to the Bridge and does all HTTP. Child drivers never talk to the Bridge directly; they send commands to the gateway over a shared provider binding and receive state back the same way. The vocabulary between child and gateway is small:

- Child to gateway: GET_DEVICE_LIST, REGISTER, ACTION, GET_STATE (and keypad equivalents).
- Gateway to child: DEVICE_LIST, META, STATE (and KEYPAD_LIST, KEYPAD_META, KEYPAD_EVENT).

Because the provider binding is a broadcast bus, every child receives every gateway message. Each device message is tagged with the target device ID, and children ignore anything not addressed to their own device. This lets any number of device children coexist without cross-talk.

### Real-time push (BPUP)

The gateway subscribes to Bond Push over UDP (port 30007) and keeps the subscription alive. Bond pushes datagrams for device and group state changes and for keypad keystream events, regardless of whether the change originated from Control4 or from a physical remote. These drive the near-instant status updates in Navigator.

### Polling

Polling is a backup to push, not the primary feedback path:

- Device state is polled at Poll Interval when push is offline, and backs off to 60s once push is confirmed online.
- Keypad battery and signal are polled on a separate slow loop (every 5 minutes), since these change slowly and presses come via push.
- If the push connection drops, device polling automatically returns to the responsive interval and resumes the 60s backoff when push reconnects.

## Device notes

### Fireplace

Presented as a dimmer: on/off toggles flame power, and level sets flame height (SetFlame) on devices that support it. Fireplaces that only support on/off ignore the level and treat any level above zero as on. Fan and light sub-features on the same fireplace can be added as additional proxies if needed.

### Heater

Presented as a dimmer: on/off toggles power, level sets heat (SetHeat). Includes timer actions (30 minutes, 60 minutes, cancel) that map to Bond's SetTimer, and a read-only Timer Remaining property fed from device state.

### Generic

A simple on/off switch for Bond generic devices that expose only power control.

### Shades

Shade position reflects what Bond reports. Most RF shades are open-loop, so Bond reports the commanded state rather than a measured position, and there is no live travel tracking. Commanded state (open, closed, and target level where supported) is reflected near-instantly.

## Troubleshooting

- No devices in a child dropdown: confirm the gateway has an IP and token, wait for discovery, then use Refresh Device List. Check Discovered Devices in the gateway properties.
- State not updating from physical remotes: confirm BPUP is online. With gateway debug on, look for the push connection reaching ONLINE and `device poll every 60s (bpup=true)`. Incoming changes log as BPUP state lines.
- Action fails: enable gateway debug and confirm the action name matches what the device advertises in Print Device Table. Not every device supports every action.
- Keypad buttons do nothing in programming: use Recreate Buttons on the keypad child to re-register, then reload.

Set Debug Mode to Print (or Print and Log) on any driver to see its activity. Turn debug off in normal operation.

## Reference

- Bond local API: https://docs-local.appbond.com/
