/* Kiru address suggestions from Google Maps (Places API "New").
   KiruAddress.attach(input, {onPick}) adds a suggestion dropdown to a text field:
   - As you type, Google address/place suggestions appear (Nigeria first). Pick one with click or ↑ ↓ Enter.
   - Anything typed by hand is kept as is, so addresses Google doesn't know can still be entered manually.
   - onPick({address, state, city}) is called after a suggestion is picked (address = Google's full address).
   Needs window.KIRU_CONFIG.GOOGLE_MAPS_KEY (a browser key with "Places API (New)" enabled).
   With no key, or if Google can't be reached, attach() does nothing and the field stays a normal text box. */
(function(){
  var MIN_LEN = 3, DEBOUNCE = 250, REGIONS = ["ng"];
  var libP = null, broken = false;

  function key(){ return ((window.KIRU_CONFIG||{}).GOOGLE_MAPS_KEY||"").trim(); }

  function loadPlaces(){
    if(libP) return libP;
    libP = new Promise(function(res, rej){
      if(window.google && google.maps && google.maps.importLibrary) return res();
      window.__kiruMapsReady = function(){ res(); };
      var s = document.createElement("script");
      s.src = "https://maps.googleapis.com/maps/api/js?key="+encodeURIComponent(key())+"&loading=async&v=weekly&callback=__kiruMapsReady";
      s.async = true;
      s.onerror = function(){ rej(new Error("Google Maps script failed to load")); };
      document.head.appendChild(s);
    }).then(function(){ return google.maps.importLibrary("places"); });
    libP.catch(function(e){ fail(e); });
    return libP;
  }
  function fail(e){
    if(!broken) console.warn("Address suggestions switched off (addresses can still be typed by hand):", e && e.message || e);
    broken = true; hide();
  }

  // ---- dropdown ----
  var box = null, cur = null, list = [], idx = -1;
  function ensureBox(){
    if(box) return box;
    var css = document.createElement("style");
    css.textContent =
      "#kiru-addr{position:fixed;z-index:2147483001;display:none;max-height:280px;overflow:auto;background:#fff;color:#111;"+
      "border:1px solid #c9ced6;border-radius:8px;box-shadow:0 6px 20px rgba(0,0,0,.18);font:14px/1.3 system-ui,sans-serif;padding:4px 0}"+
      "#kiru-addr .it{padding:7px 12px;cursor:pointer}"+
      "#kiru-addr .it b{font-weight:600}#kiru-addr .it small{display:block;color:#666;font-size:12px}"+
      "#kiru-addr .it.on,#kiru-addr .it:hover{background:#e8f0fe}"+
      "#kiru-addr .ft{padding:4px 12px 2px;font-size:11px;color:#888;text-align:right;border-top:1px solid #eee;margin-top:2px}"+
      "@media (prefers-color-scheme:dark){#kiru-addr{background:#1f2430;color:#eee;border-color:#3a4150}"+
      "#kiru-addr .it small{color:#aaa}#kiru-addr .it.on,#kiru-addr .it:hover{background:#2f3a52}#kiru-addr .ft{border-color:#3a4150}}";
    document.head.appendChild(css);
    box = document.createElement("div"); box.id = "kiru-addr";
    box.addEventListener("mousedown", function(e){
      e.preventDefault();                                   // keep focus in the field
      var t = e.target.closest(".it"); if(t) choose(+t.dataset.i);
    });
    document.body.appendChild(box);
    return box;
  }
  function hide(){ if(box) box.style.display = "none"; list = []; idx = -1; }
  function place(){
    if(!box || !cur || box.style.display!=="block") return;
    var r = cur.getBoundingClientRect();
    box.style.left = Math.max(4, r.left)+"px";
    box.style.width = Math.max(r.width, 260)+"px";
    var below = window.innerHeight - r.bottom;
    if(below < 200 && r.top > below){ box.style.top = "auto"; box.style.bottom = (window.innerHeight-r.top+2)+"px"; }
    else { box.style.bottom = "auto"; box.style.top = (r.bottom+2)+"px"; }
  }
  function esc(s){ return String(s||"").replace(/[&<>"]/g, function(c){ return {"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]; }); }
  function render(){
    var b = ensureBox();
    if(!list.length){ hide(); return; }
    b.innerHTML = list.map(function(p, i){
      var main = p.mainText ? p.mainText.toString() : p.text.toString();
      var sec = p.secondaryText ? p.secondaryText.toString() : "";
      return '<div class="it" data-i="'+i+'"><b>'+esc(main)+'</b>'+(sec?'<small>'+esc(sec)+'</small>':'')+'</div>';
    }).join("") + '<div class="ft">Suggestions by Google · keep typing to enter an address manually</div>';
    idx = -1; b.style.display = "block"; place();
  }
  function mark(){
    if(!box) return;
    box.querySelectorAll(".it").forEach(function(c, i){ c.classList.toggle("on", i===idx); });
    var on = box.querySelector(".it.on"); if(on) on.scrollIntoView({block:"nearest"});
  }

  // ---- per-field state ----
  function attach(input, opts){
    if(!input || input.__kiruAddr || !key() || broken) return;
    input.__kiruAddr = {opts: opts||{}, token: null, timer: null, seq: 0};
    input.setAttribute("data-no-suggest", "");             // the shared typed-history dropdown stays off here
    input.setAttribute("autocomplete", "off");
    loadPlaces();                                          // start loading early
    input.addEventListener("input", function(e){
      if(e.__kiruPick) return;
      var st = input.__kiruAddr; clearTimeout(st.timer);
      var q = input.value.trim();
      if(q.length < MIN_LEN || broken){ hide(); return; }
      st.timer = setTimeout(function(){ fetchFor(input, q); }, DEBOUNCE);
    });
    input.addEventListener("keydown", function(e){
      if(!box || box.style.display!=="block" || cur!==input) return;
      if(e.key==="ArrowDown"){ e.preventDefault(); idx = (idx+1) % list.length; mark(); }
      else if(e.key==="ArrowUp"){ e.preventDefault(); idx = (idx-1+list.length) % list.length; mark(); }
      else if(e.key==="Enter" && idx>=0){ e.preventDefault(); choose(idx); }
      else if(e.key==="Escape"){ hide(); }
    });
    input.addEventListener("blur", function(){ setTimeout(function(){ if(document.activeElement!==input && cur===input) hide(); }, 0); });
  }

  function fetchFor(input, q){
    var st = input.__kiruAddr, my = ++st.seq;
    loadPlaces().then(function(lib){
      if(!st.token) st.token = new lib.AutocompleteSessionToken();
      return lib.AutocompleteSuggestion.fetchAutocompleteSuggestions({input: q, sessionToken: st.token, includedRegionCodes: REGIONS});
    }).then(function(r){
      if(my !== st.seq || document.activeElement !== input) return;   // a newer search, or the user moved on
      cur = input;
      list = ((r && r.suggestions) || []).map(function(s){ return s.placePrediction; }).filter(Boolean).slice(0, 6);
      render();
    }).catch(fail);
  }

  function choose(i){
    var input = cur, p = list[i]; if(!input || !p) return;
    var st = input.__kiruAddr;
    hide();
    setValue(input, p.text.toString());                    // show the suggestion straight away
    var place = p.toPlace();
    place.fetchFields({fields: ["formattedAddress", "addressComponents"]}).then(function(){
      st.token = null;                                     // a pick ends the billing session
      var comps = place.addressComponents || [];
      var get = function(type){ var c = comps.find(function(x){ return (x.types||[]).indexOf(type)>=0; }); return c ? c.longText : ""; };
      var name = p.mainText ? p.mainText.toString() : "";
      var addr = place.formattedAddress || p.text.toString();
      // keep a business/landmark name in front when Google's formatted address leaves it out
      if(name && addr.toLowerCase().indexOf(name.toLowerCase()) < 0) addr = name + ", " + addr;
      setValue(input, addr);
      var state = get("administrative_area_level_1"), city = get("locality") || get("administrative_area_level_2");
      if(st.opts.onPick) st.opts.onPick({address: addr, state: state, city: city});
    }).catch(function(e){ st.token = null; console.warn("Could not fetch place details:", e && e.message || e); });
  }
  function setValue(input, v){
    input.value = v;
    var ev = new Event("input", {bubbles: true}); ev.__kiruPick = true;
    input.dispatchEvent(ev);
  }

  window.addEventListener("scroll", place, true);
  window.addEventListener("resize", place);
  window.KiruAddress = { attach: attach, enabled: function(){ return !!key() && !broken; } };
})();
