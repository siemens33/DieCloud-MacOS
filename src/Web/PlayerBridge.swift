import Foundation

/// Скрипты управления плеером в WKWebView: используют API `window.__diecloude`
/// с безопасным DOM-фолбэком, ограниченным панелью `.playControls`.
enum PlayerScripts {
    static let play = """
    (function(){
      if (window.__diecloude && typeof window.__diecloude.play === 'function') {
        return window.__diecloude.play();
      }
      var root = document.querySelector('.playControls, [data-testid="play-controls"]');
      if (!root) return false;
      var b = root.querySelector('.playControls__play, button.playControl');
      if (b && !b.classList.contains('playing')) { b.click(); return true; }
      var a = document.querySelector('audio');
      if (a && a.paused) { a.play(); return true; }
      return false;
    })();
    """

    static let pause = """
    (function(){
      if (window.__diecloude && typeof window.__diecloude.pause === 'function') {
        return window.__diecloude.pause();
      }
      var root = document.querySelector('.playControls, [data-testid="play-controls"]');
      if (!root) return false;
      var b = root.querySelector('.playControls__play, button.playControl');
      if (b && b.classList.contains('playing')) { b.click(); return true; }
      var a = document.querySelector('audio');
      if (a && !a.paused) { a.pause(); return true; }
      return false;
    })();
    """

    static let togglePlay = """
    (function(){
      if (window.__diecloude && typeof window.__diecloude.togglePlay === 'function') {
        return window.__diecloude.togglePlay();
      }
      var root = document.querySelector('.playControls, [data-testid="play-controls"]');
      if (!root) return false;
      var b = root.querySelector('.playControls__play, button.playControl');
      if (!b) {
        var all = root.querySelectorAll('button[aria-label]');
        for (var i = 0; i < all.length; i++) {
          if (/play current|pause current|воспроизвед|пауз/i.test(all[i].getAttribute('aria-label') || '')) { b = all[i]; break; }
        }
      }
      if (b) { b.click(); return true; }
      var a = document.querySelector('audio');
      if (a) { a.paused ? a.play() : a.pause(); return true; }
      return false;
    })();
    """

    static let nextTrack = """
    (function(){
      if (window.__diecloude && typeof window.__diecloude.next === 'function') {
        return window.__diecloude.next();
      }
      var root = document.querySelector('.playControls, [data-testid="play-controls"]');
      if (!root) return false;
      var b = root.querySelector('.skipControl__next, .playControls__next, .skipControls__next, button[title*="next" i], button[aria-label*="next" i], button[aria-label*="следующ" i]');
      if (b && !b.disabled && !b.classList.contains('disabled')) {
        try { b.click(); return true; } catch(_) {}
      }
      try {
        document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', code: 'ArrowRight', keyCode: 39, which: 39, shiftKey: true, bubbles: true, cancelable: true }));
        return true;
      } catch(_) {}
      return false;
    })();
    """

    static let previousTrack = """
    (function(){
      if (window.__diecloude && typeof window.__diecloude.prev === 'function') {
        return window.__diecloude.prev();
      }
      var root = document.querySelector('.playControls, [data-testid="play-controls"]');
      if (!root) return false;
      var b = root.querySelector('.skipControl__previous, .playControls__prev, .playControls__previous, .skipControls__previous, button[title*="prev" i], button[aria-label*="previous" i], button[aria-label*="предыдущ" i]');
      if (b && !b.disabled && !b.classList.contains('disabled')) {
        try { b.click(); return true; } catch(_) {}
      }
      try {
        document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', code: 'ArrowLeft', keyCode: 37, which: 37, shiftKey: true, bubbles: true, cancelable: true }));
        return true;
      } catch(_) {}
      return false;
    })();
    """

    static func seekBy(_ deltaSeconds: Double) -> String {
        "window.__diecloude?.seekBy(\(deltaSeconds));"
    }

    static func seekTo(_ seconds: Double) -> String {
        "window.__diecloude?.seek(\(seconds));"
    }

    static func changeVolume(_ delta: Double) -> String {
        "window.__diecloude?.changeVolume(\(delta));"
    }

    static func setVolume(_ value: Double) -> String {
        "window.__diecloude?.setVolume(\(value));"
    }

    static let toggleMute = "window.__diecloude?.toggleMute();"

    static let toggleLike = "window.__diecloude?.toggleLike();"
}
