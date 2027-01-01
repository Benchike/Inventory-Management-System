/* Shared helpers for cash-requests.html, payroll.html and operating-expenses.html (load after access.js). */
const SUPA={url:"https://mfthkjtoggofjjmwyekt.supabase.co",key:"sb_publishable_la6NVRk4WPj5e4FDNB_rMQ_ArsAf3jV"};
let SB=null;
const CATEGORIES=["Vehicle fuel","Transport","On-site labour","Materials & tools","Vehicle repairs & maintenance","Logistics & haulage","Accommodation & feeding","Airtime & data","Office & admin","Utilities","Other"];
const METHODS=["Bank transfer","Cash","Card","POS","Other"];

const $=id=>document.getElementById(id);
const esc=s=>(s==null?"":String(s)).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&#39;");
const money=n=>"₦"+Number(n||0).toLocaleString("en-NG",{minimumFractionDigits:Number(n)%1?2:0,maximumFractionDigits:2});
const day=s=>s?new Date(s.length===10?s+"T00:00:00":s).toLocaleDateString("en-GB",{day:"numeric",month:"short",year:"numeric"}):"";
const dayTime=s=>s?day(s)+", "+new Date(s).toLocaleTimeString("en-GB",{hour:"2-digit",minute:"2-digit"}):"";
const monthName=m=>new Date(m+"-01T00:00:00").toLocaleDateString("en-GB",{month:"long",year:"numeric"});
const iso=d=>d.getFullYear()+"-"+String(d.getMonth()+1).padStart(2,"0")+"-"+String(d.getDate()).padStart(2,"0");
const today=()=>iso(new Date());
const sum=(a,f=x=>x.amount)=>a.reduce((s,x)=>s+Math.round(Number(f(x))*100),0)/100;
const opts=(list,sel,first)=>(first!=null?`<option value="">${esc(first)}</option>`:"")+(sel&&!list.includes(sel)?[sel,...list]:list).map(o=>`<option${o===sel?" selected":""}>${esc(o)}</option>`).join("");
const uniq=a=>[...new Map(a.map(x=>String(x||"").trim()).filter(Boolean).map(x=>[x.toLowerCase(),x])).values()].sort((x,y)=>x.localeCompare(y));
const dataList=(id,a)=>`<datalist id="${id}">${uniq(a).map(x=>`<option value="${esc(x)}">`).join("")}</datalist>`;

/* ---- page frame ---- */
document.body.insertAdjacentHTML("afterbegin",`<div class="wrap" id="wrap" data-noresume><header>
  <a class="logo" href="index.html"><img id="logo" alt="Kiru Energy home"></a>
  <div class="hc"><a class="btn" href="index.html">Home</a><button class="btn icon" id="themeToggle" aria-label="Switch light or dark"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/></svg></button></div>
  </header><main id="main"><p class="note">Loading…</p></main></div><div id="layer" data-noresume></div><div class="toast" id="toast" role="status"></div>`);
function applyTheme(t){ document.documentElement.setAttribute("data-theme",t); $("logo").src="/logo-"+t+".png"; }
applyTheme(matchMedia("(prefers-color-scheme: dark)").matches?"dark":"light");
$("themeToggle").onclick=()=>applyTheme(document.documentElement.getAttribute("data-theme")==="dark"?"light":"dark");
let toastT; function toast(m){ const t=$("toast"); if(!t) return; t.textContent=m; t.classList.add("on"); clearTimeout(toastT); toastT=setTimeout(()=>t.classList.remove("on"),3500); }

/* ---- data ---- */
// PGRST205 / 42P01 / PGRST202: the tables or functions are not in the database yet
const notSetUp=e=>!!e&&["PGRST205","42P01","PGRST202","42883"].includes(e.code);
const SETUP='<div class="msg warn"><span>One step left: run <b>add_cash_requests_payroll_expenses.sql</b> in Supabase (SQL Editor, New query), then reload this page.</span></div>';
const SIGNIN='<div class="msg warn"><span>You are not signed in.</span><a class="btn main" href="index.html">Sign in</a></div>';
// Supabase returns at most 1000 rows at a time
async function fetchAll(q){ let out=[]; for(let i=0;;i+=1000){ const r=await q().range(i,i+999); if(r.error) return r; out=out.concat(r.data||[]); if((r.data||[]).length<1000) return {data:out}; } }
function live(table,fn){ SB.channel("kiru-"+table).on("postgres_changes",{event:"*",schema:"public",table},fn).subscribe(); document.addEventListener("visibilitychange",()=>{ if(!document.hidden) fn(); }); }
async function projectNames(){ try{ const r=await SB.from("project_sites").select("site_no,shop_location"); return (r.data||[]).map(x=>[x.shop_location,x.site_no].filter(Boolean).join(" · ")); }catch(e){ return []; } }

/* ---- amounts ---- */
const amountOf=el=>{ const v=String(el.value).replace(/,/g,"").trim(); return /^\d+(\.\d{1,2})?$/.test(v)?Number(v):0; };
function amountInput(el){
  el.addEventListener("input",()=>{
    const left=el.value.slice(0,el.selectionStart).replace(/[^\d.]/g,"").length;
    let [w,...d]=el.value.replace(/[^\d.]/g,"").split("."); w=w.replace(/^0+(?=\d)/,"");
    el.value=w.replace(/\B(?=(\d{3})+$)/g,",")+(d.length?"."+d.join("").slice(0,2):"");
    let p=0,c=0; while(p<el.value.length&&c<left){ if(el.value[p]!==",") c++; p++; } el.setSelectionRange(p,p);
  });
}
const amountText=n=>n?Number(n).toLocaleString("en-US",{minimumFractionDigits:n%1?2:0,maximumFractionDigits:2}):"";

/* ---- dialog ---- */
let lastFocus=null;
function openDlg(title,body,foot){
  if(!$("layer").firstChild) lastFocus=document.activeElement;
  $("layer").innerHTML=`<div class="ov"><form class="dlg" role="dialog" aria-modal="true" aria-labelledby="dlgT" novalidate><div class="dlg-h"><h2 id="dlgT" tabindex="-1" style="outline:none">${title}</h2><button type="button" class="x" id="dlgX" aria-label="Close">✕</button></div><div class="dlg-b">${body}</div><div class="dlg-f" id="dlgF">${foot}</div></form></div>`;
  $("wrap").inert=true; document.body.style.overflow="hidden"; $("dlgX").onclick=closeDlg;
  const f=$("layer").querySelector("form"); f.onsubmit=e=>e.preventDefault(); f.oninput=()=>{ f.dataset.dirty=1; };
  (f.querySelector("[data-first]")||$("dlgT")).focus();
  return f;
}
function closeDlg(){ $("layer").innerHTML=""; $("wrap").inert=false; document.body.style.overflow=""; if(lastFocus&&lastFocus.isConnected) lastFocus.focus(); }
document.addEventListener("keydown",e=>{ if(e.key==="Escape"&&$("layer")&&$("layer").firstChild&&!$("layer").querySelector("form").dataset.dirty) closeDlg(); });   // typed work is not thrown away by Escape
function dlgErr(m,el){ let p=$("dlgErr"); if(!p){ p=document.createElement("p"); p.id="dlgErr"; p.className="err"; p.setAttribute("role","alert"); p.style.flexBasis="100%"; $("dlgF").prepend(p); } p.textContent=m; if(el) el.focus(); }
// Runs a save once: buttons are off until it finishes, and an error stays on screen with everything typed still there.
async function busy(fn){
  const bs=[...$("layer").querySelectorAll("button")]; bs.forEach(b=>b.disabled=true);
  let r; try{ r=await fn(); }catch(e){ r={error:e}; }
  bs.forEach(b=>b.disabled=false);
  if(r&&r.error){ dlgErr("Not saved: "+(r.error.message||"check your connection and try again")); return false; }
  return true;
}

/* ---- receipts: pictures are made smaller before saving ---- */
const readFile=f=>new Promise((ok,no)=>{ const r=new FileReader(); r.onload=()=>ok(r.result); r.onerror=no; r.readAsDataURL(f); });
async function shrink(f){
  const url=URL.createObjectURL(f);
  try{
    const im=await new Promise((ok,no)=>{ const i=new Image(); i.onload=()=>ok(i); i.onerror=()=>no(new Error("cannot open")); i.src=url; });
    const k=Math.min(1,1500/Math.max(im.width,im.height)), c=document.createElement("canvas"); c.width=Math.round(im.width*k); c.height=Math.round(im.height*k);
    const x=c.getContext("2d"); x.fillStyle="#fff"; x.fillRect(0,0,c.width,c.height); x.drawImage(im,0,0,c.width,c.height);
    return c.toDataURL("image/jpeg",.8);
  }finally{ URL.revokeObjectURL(url); }
}
const SAFE=/^data:(image\/(?:jpeg|png|webp)|application\/pdf);base64,[A-Za-z0-9+/=]+$/;
function showFile(f){
  const m=SAFE.exec(f.data); if(!m) return;
  const b=atob(f.data.split(",")[1]), a=new Uint8Array(b.length); for(let i=0;i<b.length;i++) a[i]=b.charCodeAt(i);
  const u=URL.createObjectURL(new Blob([a],{type:m[1]})); window.open(u,"_blank"); setTimeout(()=>URL.revokeObjectURL(u),60000);
}
function filesHtml(files,edit){ return files.map((f,i)=>{ const m=SAFE.exec(f.data); return m?`<div class="file"><button type="button" class="open" data-open="${i}" aria-label="Open ${esc(f.name)}">${m[1]==="application/pdf"?"PDF":`<img alt="" src="${f.data}">`}</button><small>${esc(f.name)}</small>${edit?`<button type="button" class="rm" data-rm="${i}" aria-label="Remove ${esc(f.name)}">✕</button>`:""}</div>`:""; }).join(""); }
function wireFiles(box,files,onRemove){ box.querySelectorAll("[data-open]").forEach(b=>b.onclick=()=>showFile(files[b.dataset.open])); box.querySelectorAll("[data-rm]").forEach(b=>b.onclick=()=>onRemove(+b.dataset.rm)); }
const pickerHtml=label=>`<div class="f"><span>${label}</span><div class="files" id="fFiles"></div><label class="btn" id="fAdd" style="margin-top:10px;font-weight:700;display:inline-flex;position:relative">Add photo or PDF<input type="file" id="fFile" accept="image/*,application/pdf" multiple style="position:absolute;inset:0;opacity:0;cursor:pointer"></label></div>`;
function picker(files){
  const draw=()=>{ const b=$("fFiles"); if(!b) return; b.innerHTML=filesHtml(files,true); b.style.paddingTop=files.length?"8px":0; $("fAdd").style.display=files.length<5?"inline-flex":"none"; wireFiles(b,files,i=>{ files.splice(i,1); draw(); }); };
  $("fFile").onchange=async e=>{
    const list=[...e.target.files]; e.target.value="";
    for(const f of list){
      if(files.length>=5){ dlgErr("You can attach up to 5 files."); break; }
      try{
        let data;
        if(f.type==="application/pdf"){ if(f.size>2*1024*1024){ dlgErr(f.name+" is over 2 MB. Attach a smaller PDF or a photo of it."); continue; } data=await readFile(f); }
        else data=await shrink(f);
        if(SAFE.test(data)) files.push({name:f.name.slice(0,80),data}); else dlgErr(f.name+" is not a photo or PDF.");
      }catch(x){ dlgErr(f.name+" could not be opened. Attach a JPG, PNG or PDF."); }
    }
    draw();
  };
  draw();
}

/* ---- spreadsheet download ---- */
function csv(name,head,rows){
  const c=v=>{ if(typeof v==="number") return v; v=String(v==null?"":v); if(/^[=+\-@\t\r]/.test(v)) v="'"+v; return '"'+v.replace(/"/g,'""')+'"'; };
  const a=document.createElement("a"); a.href=URL.createObjectURL(new Blob(["\ufeff"+[head,...rows].map(r=>r.map(c).join(",")).join("\r\n")],{type:"text/csv"})); a.download=name+".csv"; a.click(); setTimeout(()=>URL.revokeObjectURL(a.href),5000);
}
// Period filter: this month, earlier months that have records, or everything
function periodOptions(months,sel){ const now=today().slice(0,7), l=[...new Set([now,...months])].sort().reverse(); return l.map(m=>`<option value="${m}"${m===sel?" selected":""}>${m===now?"This month":monthName(m)}</option>`).join("")+[...new Set(l.map(m=>m.slice(0,4)))].map(y=>`<option value="${y}"${y===sel?" selected":""}>All of ${y}</option>`).join("")+`<option value=""${sel===""?" selected":""}>All time</option>`; }
