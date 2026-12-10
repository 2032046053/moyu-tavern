{{flutter_js}}
{{flutter_build_config}}

(function () {
  var ua = (navigator.userAgent || '').toLowerCase();
  var isMobile = /android|iphone|ipad|ipod|mobile|micromessenger|harmonyos|mqqbrowser|weibo|dingtalk/.test(ua) ||
      (window.innerWidth > 0 && window.innerWidth < 960);

  // 若手机端曾残留旧版 Flutter Service Worker，静默注销以防旧版高内存缓存包继续生效
  if (isMobile && 'serviceWorker' in navigator && navigator.serviceWorker.getRegistrations) {
    try {
      navigator.serviceWorker.getRegistrations().then(function (regs) {
        regs.forEach(function (reg) {
          var url = (reg.active && reg.active.scriptURL) ||
              (reg.waiting && reg.waiting.scriptURL) ||
              (reg.installing && reg.installing.scriptURL) || '';
          if (url.indexOf('flutter_service_worker') !== -1) {
            reg.unregister();
          }
        });
      }).catch(function () {});
    } catch (_) {}
  }

  // 手机网页 / 微信 XWeb 内核强制收敛 CanvasKit 最大 WebGL 表面数，防止多表面分配触发渲染进程 OOM 崩溃
  var loadOptions = {
    config: isMobile ? { canvasKitMaximumSurfaces: 2 } : {},
    onEntrypointLoaded: async function (engineInitializer) {
      var appRunner = await engineInitializer.initializeEngine(
        isMobile ? { canvasKitMaximumSurfaces: 2 } : {}
      );
      await appRunner.runApp();
      var splash = document.getElementById('moyu-boot-splash');
      if (splash) {
        splash.style.opacity = '0';
        setTimeout(function () {
          if (splash && splash.parentNode) splash.parentNode.removeChild(splash);
        }, 280);
      }
    }
  };

  _flutter.loader.load(loadOptions);
})();
