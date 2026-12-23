import Foundation

/// 注入到 WKWebView 的嗅探脚本：把页面里的视频 / 音频 / 流地址回传给原生层。
enum MediaSnifferJavaScript {
    static let source = """
    (function () {
      if (window.__loopboxSniffer) { return; }
      window.__loopboxSniffer = true;
      var sent = {};
      var pattern = /\\.(mp4|m3u8|webm|mov|m4v|mp3|m4a|aac|flv)(\\?|$)/i;

      function post(raw, kind) {
        if (!raw || typeof raw !== 'string') { return; }
        var url = raw;
        if (url.indexOf('blob:') === 0) { return; }
        if (url.indexOf('http') !== 0 && url.indexOf('//') !== 0) { return; }
        if (url.indexOf('//') === 0) { url = location.protocol + url; }
        if (!pattern.test(url)) { return; }
        if (sent[url]) { return; }
        sent[url] = 1;
        try {
          window.webkit.messageHandlers.mediaFound.postMessage({ url: url, kind: kind || '' });
        } catch (e) {}
      }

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
          var html = document.documentElement.outerHTML;
          var re = /https?:\\/\\/[^\\s"'<>\\\\]+\\.(?:mp4|m3u8|webm|mov|m4v|mp3|m4a|aac|flv)(?:\\?[^\\s"'<>\\\\]*)?/gi;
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
