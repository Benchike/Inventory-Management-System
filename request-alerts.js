/* Alerts for cash requests. access.js loads this on every page for people who have the tool.
   - Approvers: a pop-up with a sound the moment somebody sends a request.
   - The person who asked: a pop-up when it is approved, paid or declined.
   - If the Kiru tab is in the background, a desktop notification is sent instead (when allowed) and the pop-up waits.
   - The home page shows the number waiting on #reqBell.
   It works while Kiru is open in a browser tab. Anything missed shows up the next time it is opened. */
(function(){
  var SB=null, ME=null, approver=null, busy=false, again=false, box=null, ch=null, PAGE="cash-requests.html";
  var DONE={Approved:"approved",Paid:"paid",Declined:"declined"};

  function el(tag,css,text){ var e=document.createElement(tag); if(css) e.style.cssText=css; if(text!=null) e.textContent=text; return e; }
  function money(n){ return "₦"+Number(n||0).toLocaleString("en-NG",{minimumFractionDigits:Number(n)%1?2:0,maximumFractionDigits:2}); }
  function get(k){ try{ return JSON.parse(localStorage.getItem(k)||"{}"); }catch(e){ return {}; } }
  // remembers what was already shown, shared by all open tabs; a request still waiting after 12 hours is shown again
  function fresh(store,keys){ var s=get(store), t=Date.now(); return keys.filter(function(k){ return !s[k]||t-s[k]>12*3600000; }); }
  function mark(store,keys){ var s=get(store), t=Date.now(); Object.keys(s).forEach(function(k){ if(t-s[k]>7*86400000) delete s[k]; }); keys.forEach(function(k){ s[k]=t; }); try{ localStorage.setItem(store,JSON.stringify(s)); }catch(e){} }

  function beep(){
    try{
      var AC=window.AudioContext||window.webkitAudioContext, ctx=new AC(), t=ctx.currentTime;
      [660,880].forEach(function(f,i){ var o=ctx.createOscillator(), g=ctx.createGain(), s=t+i*0.2; o.frequency.value=f; o.connect(g); g.connect(ctx.destination);
        g.gain.setValueAtTime(0.0001,s); g.gain.exponentialRampToValueAtTime(0.25,s+0.03); g.gain.exponentialRampToValueAtTime(0.0001,s+0.19); o.start(s); o.stop(s+0.2); });
      setTimeout(function(){ ctx.close(); },1000);
    }catch(e){}
  }
  function open(id){
    if(window.KiruOpenRequest) return window.KiruOpenRequest(id);
    var u=PAGE+"?open="+encodeURIComponent(id);
    if(/^\/(index(\.html)?)?$/.test(location.pathname)) location.href=u; else window.open(u,"_blank");   // never leave a page with unsaved work
  }
  function ack(ids){ return Promise.resolve(SB.rpc("ack_cash_requests",{p_ids:ids})).then(check); }

  function card(title,rows,mine){
    if(!box||!document.body.contains(box)){ box=el("div","position:fixed;right:16px;top:16px;z-index:100003;display:flex;flex-direction:column;gap:10px;width:min(380px,calc(100vw - 32px))"); document.body.appendChild(box); }
    var c=el("div","background:#fff;color:#021431;border:1px solid #cfd9e6;border-radius:14px;padding:16px 18px;box-shadow:0 20px 44px -16px rgba(2,20,49,.55);font-family:'Plus Jakarta Sans',system-ui,sans-serif");
    c.setAttribute("role","alert");
    c.appendChild(el("div","font-size:15px;font-weight:800;margin-bottom:4px",title));
    rows.slice(0,3).forEach(function(r){
      c.appendChild(el("div","font-size:13.5px;font-weight:700;margin-top:6px",money(r.amount)+(mine?"":" · "+(r.requester_name||"Staff"))));
      var p=r.purpose||""; c.appendChild(el("div","font-size:13px;color:#4f5d70;line-height:1.4;overflow-wrap:anywhere",(p.length>110?p.slice(0,110)+"…":p)+(mine&&r.status==="Declined"&&r.decision_note?" (Reason: "+r.decision_note+")":"")));
    });
    if(rows.length>3) c.appendChild(el("div","font-size:13px;color:#4f5d70;margin-top:6px","and "+(rows.length-3)+" more"));
    var b=el("div","display:flex;gap:8px;justify-content:flex-end;margin-top:12px"), ids=rows.map(function(r){ return r.id; });
    [[mine?"OK":"Later",0],[mine?"View":"Review",1]].forEach(function(x){
      var k=el("button","font:inherit;font-size:13px;font-weight:700;cursor:pointer;border-radius:9px;min-height:38px;padding:0 15px;border:1px solid "+(x[1]?"#00a4ff":"#c9d3e0")+";background:"+(x[1]?"#00a4ff":"#fff")+";color:#04121f",x[0]); k.type="button";
      k.onclick=function(){ c.remove(); if(mine) ack(ids); if(x[1]) open(ids[0]); };
      b.appendChild(k);
    });
    c.appendChild(b); box.appendChild(c);
  }
  function desktop(title,body,key){
    try{ if("Notification" in window&&Notification.permission==="granted"){ var n=new Notification(title,{body:body,tag:key}); n.onclick=function(){ window.focus(); n.close(); }; } }catch(e){}
  }
  function bell(n,title){
    var b=document.getElementById("reqBell"), c=document.getElementById("reqBellN"); if(!b) return;
    b.style.display=n||approver?"":"none"; b.title=title; b.setAttribute("aria-label",title);
    if(c){ c.textContent=n>99?"99+":n; c.style.display=n?"":"none"; }
  }

  async function check(){
    if(!SB) return; if(busy){ again=true; return; } busy=true;
    try{
      if(approver===null){ var a=await SB.rpc("is_finance_approver"); if(a.error) return; approver=!!a.data; }   // also covers "SQL not run yet"
      var cols="id,ref,status,amount,purpose,requester_id,requester_name,submitted_at,decided_at,decision_note,paid_at";
      var q=await Promise.all([
        approver?SB.from("cash_requests").select(cols).eq("status","Pending").order("submitted_at",{ascending:false}).limit(200):{data:[]},
        SB.from("cash_requests").select(cols).eq("requester_id",ME).is("seen_at",null).in("status",Object.keys(DONE)).limit(50)]);
      if(q[0].error||q[1].error) return;
      var wait=q[0].data||[], mine=q[1].data||[];
      bell(wait.length+mine.length, approver?(wait.length+" cash request"+(wait.length===1?"":"s")+" waiting for approval"):"Your cash requests");
      tell(wait.filter(function(r){ return r.requester_id!==ME; }),false);
      tell(mine,true);
    }catch(e){ console.error("cash request check failed",e); }
    finally{ busy=false; if(again){ again=false; check(); } }
  }
  function tell(rows,mine){
    var key=function(r){ return r.id+r.status+(r.paid_at||r.decided_at||r.submitted_at); }, store=document.hidden?"kiru_req_desktop":"kiru_req_shown";
    var news=fresh(store,rows.map(key)); rows=rows.filter(function(r){ return news.indexOf(key(r))!==-1; });
    if(!rows.length) return;
    mark(store,news);
    var groups=mine?Object.keys(DONE).map(function(s){ return rows.filter(function(r){ return r.status===s; }); }).filter(function(g){ return g.length; }):[rows];
    groups.forEach(function(g){
      var t=mine?(g.length===1?"Your request "+g[0].ref+" was "+DONE[g[0].status]:g.length+" of your requests were "+DONE[g[0].status]):(g.length===1?"New cash request to approve":g.length+" cash requests to approve");
      if(document.hidden) desktop(t,money(g[0].amount)+(mine?"":" · "+g[0].requester_name)+"\n"+g[0].purpose,key(g[0])); else card(t,g,mine);
    });
    if(!document.hidden) beep();
  }
  // the home page drops all live channels when it switches view, so this is repeated with every check
  function listen(){
    if(ch&&(ch.state==="joined"||ch.state==="joining")) return;
    try{ ch=SB.channel("kiru-request-alerts").on("postgres_changes",{event:"*",schema:"public",table:"cash_requests"},check); ch.subscribe(); }catch(e){}
  }
  window.KiruRequestAlerts={
    start:function(client,user){
      if(SB) return; SB=client; ME=user.id;
      listen(); check();
      setInterval(function(){ listen(); check(); },30000);
      document.addEventListener("visibilitychange",function(){ if(!document.hidden) check(); });
    },
    refresh:check
  };
})();
