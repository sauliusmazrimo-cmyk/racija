/// JavaScript, įterpiamas į puslapį prieš jo kodą.
/// Sukuria `window.Native311` su tais pačiais metodais kaip Android programėlėje
/// ir pakeičia navigator.geolocation iPhone'o GPS (veikia ir užrakinus ekraną).
enum Shim {
    static let js = #"""
    (function(){
      if (window.Native311) return;
      var H = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.n311;
      function post(m, a){ try{ H.postMessage({m:m, a:a||[]}); }catch(e){} }
      function call(m, a){
        try{
          var r = window.prompt('__n311__', JSON.stringify({m:m, a:a||[]}));
          return (r===null || r===undefined) ? null : JSON.parse(r);
        }catch(e){ return null; }
      }
      var SYNC = ['isNative','platform','version','deviceId','clipboardText','markSeen','meshSend','meshInfo','meshDevices',
                  'hudInfo','hudSend','locationOk','compassStart','diag'];
      var ASYNC = ['alarm','alarmId','audioIdle','requestLocation','installUpdate','meshRequestPerm','meshConnect','meshDisconnect',
                   'meshSetChannel','openBtSettings','alarmStop','hudScan','hudConnect','hudDisconnect','compassStop','setStatus',
                   'exitApp','micStart','micStop','heartbeat','geoWatch','geoOnce','log'];
      var N = {};
      SYNC.forEach(function(n){ N[n] = function(){ return call(n, Array.prototype.slice.call(arguments)); }; });
      ASYNC.forEach(function(n){ N[n] = function(){ post(n, Array.prototype.slice.call(arguments)); }; });
      window.Native311 = N;

      // gyvybės ženklas: native pusė mato, ar puslapis veikia fone
      setInterval(function(){ post('heartbeat', [document.visibilityState]); }, 1000);
      window.addEventListener('error', function(e){ post('log', ['JS klaida: '+(e && e.message)]); });

      // ---- vieta per iPhone GPS ----
      if (!navigator.geolocation) return;
      var G = {seq:0, watch:{}, once:[], last:null};
      function toPos(p){
        return {coords:{latitude:p.lat, longitude:p.lon, accuracy:p.acc, altitude:p.alt, altitudeAccuracy:p.altAcc,
                        heading:(p.hdg>=0?p.hdg:null), speed:(p.spd>=0?p.spd:null)}, timestamp:p.ts};
      }
      function anyWatch(){ for (var k in G.watch) return true; return false; }
      window.__n311geo = function(p){
        G.last = p; var pos = toPos(p);
        for (var k in G.watch){ try{ G.watch[k].s(pos); }catch(e){} }
        var o = G.once; G.once = [];
        o.forEach(function(w){ clearTimeout(w.t); try{ w.s(pos); }catch(e){} });
      };
      window.__n311geoErr = function(code, msg){
        var err = {code:code, message:msg, PERMISSION_DENIED:1, POSITION_UNAVAILABLE:2, TIMEOUT:3};
        for (var k in G.watch){ try{ G.watch[k].e && G.watch[k].e(err); }catch(e){} }
        var o = G.once; G.once = [];
        o.forEach(function(w){ clearTimeout(w.t); try{ w.e && w.e(err); }catch(e){} });
      };
      var geo = {
        watchPosition: function(s, e, opt){
          var id = ++G.seq; G.watch[id] = {s:s, e:e};
          post('geoWatch', [true]);
          if (G.last) setTimeout(function(){ if (G.watch[id]) { try{ s(toPos(G.last)); }catch(x){} } }, 0);
          return id;
        },
        clearWatch: function(id){
          delete G.watch[id];
          if (!anyWatch()) post('geoWatch', [false]);
        },
        getCurrentPosition: function(s, e, opt){
          opt = opt || {};
          var maxAge = opt.maximumAge || 0;
          if (G.last && Date.now() - G.last.ts <= Math.max(maxAge, 3000)) { setTimeout(function(){ s(toPos(G.last)); }, 0); return; }
          var w = {s:s, e:e, t:null};
          if (opt.timeout && opt.timeout < 600000) w.t = setTimeout(function(){
            G.once = G.once.filter(function(x){ return x!==w; });
            if (e) try{ e({code:3, message:'timeout', PERMISSION_DENIED:1, POSITION_UNAVAILABLE:2, TIMEOUT:3}); }catch(x){}
          }, opt.timeout);
          G.once.push(w);
          post('geoOnce', []);
        }
      };
      try{
        Object.defineProperty(navigator, 'geolocation', {value: geo, configurable: true});
      }catch(e){
        try{ navigator.geolocation.watchPosition = geo.watchPosition; navigator.geolocation.clearWatch = geo.clearWatch;
             navigator.geolocation.getCurrentPosition = geo.getCurrentPosition; }catch(x){}
      }
    })();
    """#
}
