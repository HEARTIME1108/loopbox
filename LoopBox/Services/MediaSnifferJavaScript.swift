import Foundation

/// 注入到 WKWebView 的嗅探脚本：把页面里的视频 / 音频 / 流地址回传给原生层。
enum MediaSnifferJavaScript {
    static let source = """
    (function () {
      if (window.__loopboxSniffer) {
        if (window.__loopboxScan) { window.__loopboxScan(); }
        return;
      }
      window.__loopboxSniffer = true;
      var sent = {};
      var pattern = /\\.(mp4|m3u8|webm|mov|m4v|mp3|m4a|aac|flv)([?#&/]|$)/i;

      function post(raw, kind) {
        if (!raw || typeof raw !== 'string') { return; }
        var url = raw.trim();
        if (!url || url.indexOf('blob:') === 0 || url.indexOf('data:') === 0) { return; }
        url = url.split(String.fromCharCode(92, 47)).join('/');
        try { url = new URL(url, location.href).href; } catch (e) { return; }
        if (!/^https?:/i.test(url) || !pattern.test(url)) { return; }
        if (sent[url]) { return; }
        sent[url] = 1;
        try {
          window.webkit.messageHandlers.mediaFound.postMessage({ url: url, kind: kind || '' });
        } catch (e) {}
      }

      // 必须在页面脚本之前装好钩子，才能抓到首次播放就发出的 m3u8 / mp4 请求
      try {
        if (window.fetch) {
          var originalFetch = window.fetch;
          window.fetch = function (input) {
            try { post(typeof input === 'string' ? input : (input && input.url), 'fetch'); } catch (e) {}
            return originalFetch.apply(this, arguments);
          };
        }
      } catch (e) {}

      try {
        var originalOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function (method, url) {
          try { post(url, 'xhr'); } catch (e) {}
          return originalOpen.apply(this, arguments);
        };
      } catch (e) {}

      function scan() {
        try {
          document.querySelectorAll('video, audio').forEach(function (el) {
            post(el.currentSrc, 'element');
            post(el.src, 'element');
            el.querySelectorAll('source').forEach(function (s) { post(s.src, 'source'); });
          });
          document.querySelectorAll('source').forEach(function (s) { post(s.src, 'source'); });
        } catch (e) {}

        try {
          performance.getEntriesByType('resource').forEach(function (entry) {
            post(entry.name, 'network');
          });
        } catch (e) {}

        try {
          var html = document.documentElement ? document.documentElement.outerHTML : '';
          var re = /https?:\\/\\/[^\\s"'<>\\\\]+\\.(?:mp4|m3u8|webm|mov|m4v|mp3|m4a|aac|flv)(?:[?#][^\\s"'<>\\\\]*)?/gi;
          var match;
          var guardCount = 0;
          while ((match = re.exec(html)) !== null && guardCount < 60) {
            guardCount += 1;
            post(match[0], 'page');
          }
        } catch (e) {}
      }

      window.__loopboxScan = scan;
      setInterval(scan, 1500);
      document.addEventListener('click', function () { setTimeout(scan, 1200); }, true);
      document.addEventListener('play', function () { scan(); }, true);
      document.addEventListener('loadedmetadata', function () { scan(); }, true);
      scan();
    })();
    """

    /// 长截图前先把页面里的懒加载图片拉起来，并展开滚动容器
    static let expandForScreenshot = """
    (function () {
      try {
        document.querySelectorAll('img[loading=lazy]').forEach(function (img) {
          img.loading = 'eager';
          if (img.dataset && img.dataset.src && !img.src) { img.src = img.dataset.src; }
        });
      } catch (e) {}
      return document.body ? document.body.scrollHeight : 0;
    })();
    """
}
