import Foundation

/// Installed before the first page script in WKContentWorld.defaultClient.
/// No messages to the host, arbitrary selectors, page text or error strings.
enum YouziHTMLProbe {
    struct Sample: Decodable {
        let issue: YouziHTMLIssue?
        let line: Int?
        let canvas: Bool
        let button: Bool
    }

    static let monitor = #"""
    (() => {
      let issue = null, line = null;
      const flag = (kind, number) => {
        if (issue && kind !== 'dependency') return;
        issue = kind;
        line = Number.isInteger(number) && number > 0 && number < 256001 ? number : null;
      };
      addEventListener('securitypolicyviolation', () => flag('dependency'), true);
      addEventListener('error', e => {
        if (e.target !== window) return flag('dependency');
        const message = String(e.message);
        const kind = message.includes('SyntaxError') ? 'syntax'
          : message.includes('ReferenceError') ? 'reference'
          : message.includes('TypeError') ? 'type' : 'javascript';
        flag(kind, e.lineno);
      }, true);
      addEventListener('unhandledrejection', () => flag('promise'), true);

      function visible(el) {
        const r = el.getBoundingClientRect(), s = getComputedStyle(el);
        return r.width > 2 && r.height > 2 && r.right > 0 && r.bottom > 0 &&
          r.left < innerWidth && r.top < innerHeight && s.visibility === 'visible' && +s.opacity > 0;
      }
      const canvas = () => Array.from(document.querySelectorAll('canvas')).find(el =>
        el.width && el.height && visible(el));
      const button = () => Array.from(document.querySelectorAll(
        'button:not(:disabled),[role="button"],input[type="button"],input[type="checkbox"],summary,[onclick]'
      )).find(el => visible(el) && !el.closest('a,form'));
      window.samplePage = () => JSON.stringify({issue, line, canvas: !!canvas(), button: !!button()});

      // Only synthetic, local input. No user activation, native events, file
      // pickers, text entry, links, form submissions or opening other apps.
      window.probeInput = kind => {
        const keyboard = kind === 'keyboard' || kind === 'space';
        const target = keyboard ? (document.activeElement || document.body)
          : kind === 'click' ? (button() || canvas())
          : (canvas() || document.elementFromPoint(innerWidth/2, innerHeight/2));
        if (!target || target.closest('a,form')) return false;
        const rect = target.getBoundingClientRect();
        const x = Math.floor(rect.left + rect.width / 2), y = Math.floor(rect.top + rect.height / 2);
        if (!keyboard && !target.contains(document.elementFromPoint(x,y))) return false;
        const args = { clientX:x, clientY:y, bubbles:true, cancelable:true, view:window };
        if (kind === 'click') {
          const label = target.innerText;
          target.dispatchEvent(new MouseEvent('click', args));
          // Only the fact that a visible label changed leaves this world.
          if (target.isConnected && visible(target) && target.innerText !== label) return 'label';
        }
        if (keyboard) {
          const key = kind === 'space' ? {key:' ',code:'Space',keyCode:32}
            : {key:'ArrowRight',code:'ArrowRight',keyCode:39};
          for (const type of ['keydown','keyup'])
            target.dispatchEvent(new KeyboardEvent(type, {...args,...key}));
        }
        if (kind === 'wheel') target.dispatchEvent(new WheelEvent('wheel', {...args, deltaY:-140}));
        if (kind === 'drag') {
          for (const [phase, dx, buttons] of [['down',0,1],['move',32,1],['move',119,1],['up',119,0]]) {
            const event = {...args, buttons, clientX:x+dx, pointerId:1, pointerType:'mouse', isPrimary:true};
            target.dispatchEvent(new PointerEvent('pointer'+phase, event));
            target.dispatchEvent(new MouseEvent('mouse'+phase, event));
          }
        }
        return true;
      };
    })()
    """#

    /// A hidden WebKit window suspends requestAnimationFrame even with
    /// inactiveSchedulingPolicy = .none. Drive the page's own callbacks with
    /// the real elapsed clock in the disposable test view only. Input
    /// checks can advance the control and acted samples by equal intervals.
    static let frames = #"""
    (() => {
      const queue = new Map(), now = performance.now.bind(performance);
      let next = 0, frozen;
      let logged = false;
      const error = console.error.bind(console);
      console.error = (...args) => { logged = true; error(...args); };
      Object.defineProperty(window, '__youziLoggedError', { get: () => logged });
      const drawn = new WeakSet();
      for (const gl of [window.WebGLRenderingContext, window.WebGL2RenderingContext]) {
        if (!gl) continue;
        for (const name of ['drawArrays','drawElements','drawArraysInstanced','drawElementsInstanced']) {
          const draw = gl.prototype[name];
          if (!draw) continue;
          gl.prototype[name] = function (...args) {
            const result = draw.apply(this, args);
            if (this.canvas && args[name.startsWith('drawArrays') ? 2 : 1] > 0) drawn.add(this.canvas);
            return result;
          };
        }
      }
      Object.defineProperty(window, '__youziPaint', { value: () => {
        let painted = false;
        for (const canvas of document.querySelectorAll('canvas')) {
          const r = canvas.getBoundingClientRect(), s = getComputedStyle(canvas);
          if (!canvas.width || !canvas.height || s.visibility !== 'visible' || +s.opacity === 0 ||
              r.width <= 2 || r.height <= 2 || r.right <= 0 || r.bottom <= 0 ||
              r.left >= innerWidth || r.top >= innerHeight) continue;
          if (drawn.has(canvas)) return 'webgl';
          if (painted) continue;
          // A blank canvas behind a heading should not pass just because
          // there is text elsewhere in the window.
          const probe = document.createElement('canvas');
          probe.width = 96; probe.height = 60;
          const ctx = probe.getContext('2d');
          ctx.drawImage(canvas, 0, 0, 96, 60);
          const rgba = ctx.getImageData(0, 0, 96, 60).data;
          for (let i = 4; i < rgba.length; i++)
            if (Math.abs(rgba[i] - rgba[i%4]) > 10) { painted = true; break; }
        }
        return painted ? 'painted' : 'empty';
      }});
      window.requestAnimationFrame = callback => { queue.set(++next, callback); return next; };
      window.cancelAnimationFrame = id => { queue.delete(id); };
      // WebKit also suspends the document timeline in a hidden view.
      // Sample running effects only, on the same clock as the page's rAF
      // callbacks. Never start paused effects or seek scroll timelines.
      let previous;
      function sampleTimeline(time) {
        const elapsed = time - (previous ?? time);
        previous = time;
        if (!document.hidden || elapsed <= 0) return;
        for (const animation of document.getAnimations()) {
          if (animation.timeline !== document.timeline || animation.playState !== 'running') continue;
          const t = animation.currentTime;
          if (typeof t === 'number') animation.currentTime = t + elapsed * animation.playbackRate;
        }
      }
      window.__youziFrame = (pause = false, step = 0) => {
        if (pause) {
          for (const a of document.getAnimations()) a.pause();
          frozen = now();
        }
        if (frozen !== undefined) frozen += step;
        const time = frozen ?? now();
        sampleTimeline(time);
        for (const id of [...queue.keys()]) {
          if (!queue.has(id)) continue;
          const callback = queue.get(id); queue.delete(id);
          callback.call(window, time);
        }
        return true;
      };
      return true;
    })()
    """#
}
