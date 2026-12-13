// SPDX-FileCopyrightText: MailCraft contributors (ohos port)
// SPDX-License-Identifier: MIT OR Apache-2.0
// P1c: the egui UI page. An XComponent SURFACE (libraryname "entry") is the native window the
// Rust render worker (native/ohos-bridge/src/render.rs) paints the MailCraft egui UI onto. The
// frame is pumped by a timer (entry.eguiFrame ~60 Hz); touch/keys reach egui through the XComponent
// callbacks in napi_init.cpp. The placeholder UI is in render.rs; P1c-1b swaps it for
// MailApp::logic(ctx).
import entry from 'libentry.so';
import { common } from '@kit.AbilityKit';
import display from '@ohos.display';
import i18n from '@ohos.i18n';
import deviceInfo from '@ohos.deviceInfo';

@Entry
@Component
struct Index {
  @State startupVisible: boolean = true;
  @State failure: string = '';
  @State statusText: string = '启动 MailCraft egui…';
  // The system soft keyboard for egui's text fields. egui can't summon the on-screen keyboard on
  // its own (it paints onto a native XComponent, not an ArkUI input). We drive a hidden TextInput
  // ("mc-ime"): when egui reports it wants keyboard input (entry.eguiKeyboardWanted(), a text field
  // is focused) we focus the capture box to pop the system keyboard, and each keystroke is forwarded
  // back into egui through eguiInput (onChange -> onImeChange). egui owns the real text; the box is
  // cleared after each keystroke so the next change is a fresh delta.
  private imeFocused: boolean = false;
  // Throttle for re-requesting focus while egui wants the keyboard but the capture box
  // keeps losing focus (e.g. the system suppressed the soft keyboard for an invisible
  // component). Without a throttle the 16 ms pump would fire requestFocus ~60x/s.
  private lastImeAttemptMs: number = 0;
  @State imeBuffer: string = '';
  private frameTimer: number = -1;
  private context: common.UIAbilityContext =
    this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.startRender();
  }

  aboutToDisappear(): void {
    if (this.frameTimer >= 0) {
      clearInterval(this.frameTimer);
      this.frameTimer = -1;
    }
    try {
      entry.eguiActive(false);
    } catch (err) {
      console.warn(`MC-RENDER: active(false) failed: ${(err as Error).message}`);
    }
  }

  // Forward the system back gesture/key to egui as an Escape key.
  onBackPress(): boolean {
    try {
      entry.eguiInput(JSON.stringify({
        kind: 'key',
        code: 2070,
        action: 1,
        ctrl: false,
        shift: false,
        alt: false,
        text: '',
      }));
      entry.eguiInput(JSON.stringify({
        kind: 'key',
        code: 2070,
        action: 0,
        ctrl: false,
        shift: false,
        alt: false,
        text: '',
      }));
    } catch (err) {
      console.warn(`MC-RENDER: back key forward failed: ${(err as Error).message}`);
    }
    return true;
  }

  // ---- System soft keyboard for egui's text fields ----
  // egui paints onto a native XComponent and cannot summon the on-screen keyboard itself. We drive a
  // hidden TextInput ("mc-ime"): when egui reports it wants keyboard input (entry.eguiKeyboardWanted(),
  // a text field is focused) we focus the capture box to pop the system keyboard; each keystroke is
  // forwarded back to egui through eguiInput. egui owns the real text; the box is cleared after each
  // keystroke so the next change is a fresh delta.
  private syncIme(): void {
    let wanted = false;
    try {
      wanted = entry.eguiKeyboardWanted();
    } catch (err) {
      console.warn(`MC-RENDER: eguiKeyboardWanted failed: ${(err as Error).message}`);
    }
    if (wanted && !this.imeFocused) {
      // Throttled retry: the previous code latched imeFocused=true on the FIRST attempt
      // and never tried again, so one failed/suppressed requestFocus disabled the soft
      // keyboard for the whole session (the "no soft keyboard on the phone" bug). Now the
      // focus state is mirrored by the box's onFocus/onBlur, and a still-unfocused box
      // re-requests at most every 800 ms while egui wants the keyboard.
      const now = Date.now();
      if (now - this.lastImeAttemptMs >= 800) {
        this.lastImeAttemptMs = now;
        this.imeBuffer = '';
        try {
          // Focus the hidden capture box -> the system pops the on-screen keyboard.
          const ok = this.getUIContext().getFocusController().requestFocus('mc-ime');
          console.info(`MC-RENDER: requestFocus(mc-ime) -> ${ok}`);
        } catch (err) {
          console.warn(`MC-RENDER: requestFocus(mc-ime) failed: ${(err as Error).message}`);
        }
      }
    } else if (!wanted && this.imeFocused) {
      this.imeFocused = false;
      try {
        // Drop focus so the keyboard hides; harmless if it fails.
        this.getUIContext().getFocusController().requestFocus('');
      } catch (err) {
        // ignore blur failure
      }
    }
  }

  // Forward one synthetic key (press=1 / release=0) to egui as a key JSON event.
  private pushKey(code: number, action: number): void {
    try {
      entry.eguiInput(JSON.stringify({
        kind: 'key', code: code, action: action, ctrl: false, shift: false, alt: false, text: '',
      }));
    } catch (err) {
      console.warn(`MC-RENDER: pushKey forward failed: ${(err as Error).message}`);
    }
  }

  // The capture box received a keyboard commit. Forward the delta to egui: inserted chars become
  // Text events (one per char), a deletion becomes one Backspace (OHOS KEYCODE_DEL=2055) per
  // removed char. `imeBuffer` now MIRRORS the box's real value so each onChange is a true delta
  // (the old code always reset it to '' -> prevLen was always 0 -> a shrinking value never took
  // the deletion branch -> Backspace was never forwarded; that was the "can type, can't delete" bug).
  private onImeChange(newValue: string): void {
    const prev = this.imeBuffer;
    this.imeBuffer = newValue;
    try {
      if (newValue.length > prev.length && newValue.startsWith(prev)) {
        const added = newValue.slice(prev.length);
        for (let i = 0; i < added.length; i++) {
          const ch = added.charAt(i);
          entry.eguiInput(JSON.stringify({
            kind: 'key', code: 0, action: 1, ctrl: false, shift: false, alt: false, text: ch,
          }));
        }
      } else if (newValue.length < prev.length) {
        const removed = prev.length - newValue.length;
        for (let i = 0; i < removed; i++) {
          this.pushKey(2055, 1);
          this.pushKey(2055, 0);
        }
      }
    } catch (err) {
      console.warn(`MC-RENDER: onImeChange forward failed: ${(err as Error).message}`);
    }
  }

  // Build the egui Context + start the render thread, then pump frames on a timer.
  private startRender(): void {
    console.info('MC-RENDER: starting egui render');
    // The device pixel ratio. On a PC/2in1 running at a >1 density a free window's
    // UIContext.vp2px(1) can report 1.0, which makes egui lay the UI out 1:1 and look
    // too small. Use the display's real densityDPI (the canonical 160dpi baseline) as the
    // primary source, falling back to vp2px, and clamp to a sane range so a 0 / NaN can't
    // shrink the UI to nothing.
    let scale = 1;
    try {
      const info = display.getDefaultDisplaySync();
      const dpi = info.densityDPI;
      if (dpi > 0) {
        scale = dpi / 160.0;
      }
      console.info(`MC-RENDER: display densityDPI=${dpi} -> scale=${scale}`);
    } catch (err) {
      console.warn(`MC-RENDER: display density failed, trying vp2px: ${(err as Error).message}`);
    }
    if (!(scale > 0)) {
      try {
        scale = this.getUIContext().vp2px(1);
      } catch (err) {
        console.warn(`MC-RENDER: vp2px failed, defaulting scale=1: ${(err as Error).message}`);
      }
    }
    if (!(scale > 0)) {
      scale = 1;
    }
    // 把沙箱目录交给原生侧作为密钥存储的落点：真实账户的密码/刷新令牌会写到
    // <filesDir>/mailcraft/secrets.json。必须在 eguiInit 之前——渲染线程在 eguiInit 时
    // 构建 Services，会把这份沙箱里的 FileSecretStore 接进 services.secrets。
    try {
      const sandboxDir = this.context.filesDir + '/mailcraft';
      const r = entry.setSandbox(sandboxDir);
      console.info(`MC-RENDER: setSandbox ${r}`);
    } catch (err) {
      console.warn(`MC-RENDER: setSandbox failed: ${(err as Error).message}`);
    }
    // 界面语言按系统自动选择：把系统 locale（如 "zh_CN"）交给桥接。UiState 的默认偏好是 "auto"，
    // 故中文系统得中文界面、英文系统得英文。必须在 eguiInit 之前——渲染线程在 eguiInit 时构建
    // MailApp，会把 system_locale 接进 services，首帧的 apply_language 才解析得出系统语言。
    try {
      const sysLocale = i18n.System.getSystemLocale();
      const lr = entry.setLocale(sysLocale);
      console.info(`MC-RENDER: setLocale ${sysLocale} ${lr}`);
    } catch (err) {
      console.warn(`MC-RENDER: setLocale failed: ${(err as Error).message}`);
    }
    // Report the device type so the UI picks the right layout: a phone shows the Outlook-for-Android
    // interface, a tablet / 2-in-1 PC keeps MailCraft's original desktop interface. Must run BEFORE
    // eguiInit — the render thread (spawned by eguiInit) reads it to set the UI's phone_layout.
    let isPhone = false;
    try {
      isPhone = deviceInfo.deviceType === 'phone';
      console.info(`MC-RENDER: deviceType=${deviceInfo.deviceType} -> isPhone=${isPhone}`);
    } catch (err) {
      // If the device-type probe is somehow unavailable, fall back to a small-screen heuristic.
      try {
        const wvp = this.getUIContext().px2vp(display.getDefaultDisplaySync().width);
        isPhone = wvp < 600;
        console.warn(`MC-RENDER: deviceType probe failed, width heuristic isPhone=${isPhone}: ${(err as Error).message}`);
      } catch (err2) {
        console.warn(`MC-RENDER: device probe failed, defaulting isPhone=false: ${(err2 as Error).message}`);
      }
    }
    try {
      entry.eguiSetPhone(isPhone);
    } catch (err) {
      console.warn(`MC-RENDER: eguiSetPhone failed: ${(err as Error).message}`);
    }
    try {
      entry.eguiInit(scale, (message: string): void => {
        console.info(`MC-NATIVE: ${message}`);
        this.statusText = message;
      });
      // The native worker draws on demand; pump a frame ~60 times a second.
      this.frameTimer = setInterval(() => {
        try {
          entry.eguiFrame();
          this.syncIme();
        } catch (err) {
          console.warn(`MC-RENDER: eguiFrame failed: ${(err as Error).message}`);
        }
      }, 16);
      // On launch, open the first message so the reading pane isn't empty (the same "open the
      // top message" Outlook does). Driven through the engine's command channel — the one path
      // the CLI / control channel use — so it mutates the real UI session and repaints the pane.
      setTimeout(() => {
        try {
          entry.eguiCommand('mail.first', '{}');
          entry.eguiCommand('view.mail', '{}');
        } catch (err) {
          console.warn(`MC-RENDER: startup select failed: ${(err as Error).message}`);
        }
      }, 3000);
      this.startupVisible = false;
      this.statusText = 'egui 渲染已启动';
      console.info('MC-RENDER: egui render started, scale=' + scale);
    } catch (err) {
      const m = err instanceof Error ? err.message : String(err);
      this.failure = m;
      console.error(`MC-RENDER: start failed: ${m}`);
    }
  }

  build() {
    Stack() {
      // The native egui surface. libraryname "entry" -> libentry.so, whose Init registers the
      // XComponent callbacks (surface attach/resize/detach + touch/keys -> egui input).
      XComponent({
        id: 'mailcraft-egui',
        type: XComponentType.SURFACE,
        libraryname: 'entry',
      })
        .width('100%')
        .height('100%')

      // A hidden, focusable capture box that receives the system soft keyboard's commits and
      // forwards them to egui (see onImeChange / syncIme). It is 1vp and fully transparent, but
      // kept ON-SCREEN (position 0,0): a component placed outside the window bounds is treated
      // as invisible by the system IME, which refuses to pop the soft keyboard for it (the
      // "phone never shows the keyboard" bug). hitTestBehavior.None means it never intercepts
      // the touches that reach the XComponent; the keyboard is summoned by focusing this box
      // via focusControl, not by tapping it. onFocus/onBlur mirror the real focus into
      // imeFocused so syncIme can retry a suppressed focus request instead of latching once.
      TextInput({ placeholder: ' ', text: this.imeBuffer })
        .id('mc-ime')
        .width(1)
        .height(1)
        .position({ x: 0, y: 0 })
        .backgroundColor(Color.Transparent)
        .hitTestBehavior(HitTestMode.None)
        .onFocus(() => {
          this.imeFocused = true;
        })
        .onBlur(() => {
          this.imeFocused = false;
        })
        .onChange((value: string) => {
          this.onImeChange(value);
        })
        .onKeyEvent((event: KeyEvent): boolean => {
          // Backspace (OHOS KEYCODE_DEL=2055): the capture box is usually EMPTY while egui owns
          // the text, so a Backspace there causes no value change and never fires onChange — the
          // key would be lost entirely (the "can type, can't delete" bug). Catch it at the key
          // event layer instead: forward one Backspace press+release to egui on Down, and consume
          // the event (Down and Up) so the box never mutates. Char keys are NOT consumed here —
          // they flow to the box and reach egui via onChange (IME composition included).
          if (event.keyCode === 2055) {
            if (event.type === KeyType.Down) {
              this.pushKey(2055, 1);
              this.pushKey(2055, 0);
            }
            return true;
          }
          return false;
        })

      // A boot overlay until the first frame is up; a fallback if the render thread never starts.
      if (this.startupVisible) {
        Column() {
          Text('MailCraft').fontSize(30).fontWeight(FontWeight.Medium).fontColor('#4C8DFF')
          Text(this.statusText).fontSize(14).fontColor('#B8BAC2').margin({ top: 12 })
          LoadingProgress().width(22).height(22).color('#4C8DFF').margin({ top: 18 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#1A1A1A')
        .hitTestBehavior(HitTestMode.Block)
      }

      if (this.failure.length > 0) {
        Column() {
          Text('MailCraft 原生渲染错误').fontSize(18).fontColor('#FFFFFF')
          Text(this.failure).fontSize(13).fontColor('#FFFFFF').margin({ top: 10 })
          Button('重试').margin({ top: 12 }).onClick(() => {
            this.failure = '';
            this.startRender();
          })
        }
        .padding(24)
        .backgroundColor('#DD262626')
        .borderRadius(8)
        .width('80%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1A1A1A')
  }
}
