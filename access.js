/* Who can use which tool. Shared by the home page, every tool page and the admin dashboard.

   SECTIONS is the one list of tools. To add a tool: add a line here (it then appears in admin.html, where the admin
   switches it on for people), put the guard line in the new page, and add its tables to the rules in Supabase the same
   way add_admin_dashboard.sql does. Until the admin switches it on, only the admin sees it.

   This file only controls what the pages show. The database enforces the same access (add_admin_dashboard.sql). */
(function(){
  var ADMINS = ["benokpala@ourkiru.com"];   // keep in step with is_admin() in add_admin_dashboard.sql

  // home:false = not on the home page, opened by its own link
  var SECTIONS = [
    {id:"company",title:"Kiru Workspace",desc:"Company-wide operations across all teams and projects",tools:[
      {key:"inventory",ic:"box",nm:"Inventory Manager",ds:"Stock, purchase orders, requisitions & site deliveries",inv:true},
      {key:"crm",ic:"people",nm:"Sales CRM",ds:"Leads, follow-ups & deals for the sales team",href:"crm.html"},
      {key:"invoices",ic:"invoice",nm:"Invoice Generator",ds:"Draft, issue & track customer invoices",href:"invoice-generator.html"},
      {key:"receipts",ic:"receipt",nm:"Receipt Generator",ds:"Issue payment receipts to customers",href:"receipt-generator.html"},
      {key:"requests",ic:"cash",nm:"Cash Requests",ds:"Request cash or claim back what you spent",href:"cash-requests.html"},
      {key:"expenses",ic:"wallet",nm:"Operating Expenses",ds:"Fuel, transport, site labour & daily costs",href:"operating-expenses.html"},
      {key:"payroll",ic:"payroll",nm:"Payroll",ds:"Salaries, contract fees & staff payments",href:"payroll.html"},
      {key:"recruitment",ic:"brief",nm:"Recruitment",ds:"Open roles, applicants & interviews",href:"recruitment.html"},
      {key:"tasks",ic:"check",nm:"Task Management",ds:"Manage your tasks & assign work to the team",href:"task-tracker.html"},
      {key:"site_assessments",ic:"site",nm:"Site Assessment Manager",ds:"Technical site visits & energy audits",href:"site-assessment-manager.html"},
      {key:"projects",ic:"pin",nm:"Project Manager",ds:"Materials, costs, labour & maintenance per project",href:"project-site-manager.html"},
      {key:"ppe",ic:"tag",nm:"PPE Register",ds:"Track property, plant & equipment acquired",href:"ppe-register.html"},
      {key:"allon_invoices",ic:"globe",nm:"All On Grant Invoice",ds:"Invoices to All On for the TA grant (USD / NGN)",href:"allon-grant-invoice.html"},
      {key:"sales_targets",ic:"target",nm:"Sales Target Calculator",ds:"Plan sales needed to hit revenue targets",href:"sales-target-calculator.html"},
      {key:"notes",ic:"note",nm:"Notes & Reminders",ds:"Your private notes, with reminders",href:"notes.html"}]},
    {id:"lif",title:"LIF Project Manager",desc:"Local Innovation Facility programme, funded by Carbon Trust UK",tools:[
      {key:"lif_deployment_report",ic:"clip",nm:"Deployment Report",ds:"Commissioning register for Carbon Trust",href:"phase1-deployment-report.html"},
      {key:"lif_costs",ic:"coins",nm:"Deployment Cost Manager",ds:"Per-site capital cost breakdown",href:"deployment-cost-template.html"},
      {key:"lif_timesheet",ic:"clock",nm:"Time Sheet",ds:"Log work days & download period summaries",href:"lif-timesheet.html"},
      {key:"lif_intl_invoices",ic:"globe",nm:"International Invoice Generator",ds:"Overseas claims, with full bank & SWIFT details",href:"lif-intl-invoice.html"},
      {key:"lif_expenses",ic:"receipt",nm:"LIF Expenses",ds:"Project spending records",href:"lif-expenses.html",home:false}]},
    {id:"pawa",title:"Pawahauz",desc:"Energy-as-a-Service micro-grids for residential buildings",tools:[
      {key:"pawahauz_survey",ic:"bolt",nm:"Energy Usage Survey",ds:"Resident appliances & time of use, load profile & system sizing",href:"pawahauz-survey.html"},
      {key:"pawahauz_finance",ic:"chart",nm:"Financial Model",ds:"CAPEX, OPEX, tariff, LCOE, payback & IRR simulator for EaaS systems",href:"pawahauz-finance.html"}]}
  ];

  // The rules from before the dashboard existed. Used only until add_admin_dashboard.sql has been run.
  var OLD_EMAILS = ["benokpala@ourkiru.com", "cole@ourkiru.com"];
  var OLD_RESTRICTED = /^(lif_|allon_invoices$|sales_targets$|requests$|expenses$|payroll$|recruitment$)/;

  var CACHE = "kiru_access_v1", me = null;

  function email(user){ return String((user && user.email) || "").trim().toLowerCase(); }
  function isAdmin(user){ return ADMINS.indexOf(email(user)) !== -1; }
  function allKeys(){ return SECTIONS.reduce(function(a,s){ return a.concat(s.tools.map(function(t){ return t.key; })); }, []); }
  function oldRules(user){
    var full = OLD_EMAILS.indexOf(email(user)) !== -1;
    return {ready:false, admin:isAdmin(user), suspended:false, tools:allKeys().filter(function(k){ return full || !OLD_RESTRICTED.test(k); })};
  }

  // Cash request alerts (request-alerts.js) run on every page for people who have that tool.
  async function load(SB, user){
    await ask(SB, user);
    if(has("requests") && !document.getElementById("reqAlertsJs")){
      var s = document.createElement("script"); s.id = "reqAlertsJs"; s.src = "/request-alerts.js";
      s.onload = function(){ window.KiruRequestAlerts.start(SB, user); };
      document.head.appendChild(s);
    }
    return me;
  }

  // Ask the database what this person may use.
  async function ask(SB, user){
    var r;
    try{ r = await SB.rpc("my_access"); }catch(e){ r = {error:e}; }
    if(r && !r.error && r.data){
      me = {ready:true, admin:!!r.data.admin, suspended:!!r.data.suspended, tools:r.data.tools || []};
      try{ localStorage.setItem(CACHE, JSON.stringify({uid:user.id, me:me})); }catch(e){}
      return me;
    }
    if(r && r.error && (r.error.code === "PGRST202" || r.error.code === "42883")){ me = oldRules(user); return me; }   // SQL not run yet
    // Could not reach the database: use the last known answer. The database still refuses anything not allowed.
    try{ var c = JSON.parse(localStorage.getItem(CACHE) || "null"); if(c && c.uid === user.id){ me = c.me; return me; } }catch(e){}
    me = oldRules(user);
    return me;
  }

  function has(key){ return !!me && !me.suspended && (me.admin || me.tools.indexOf(key) !== -1); }

  // Home page sections with only the tools this person has; empty sections are left out.
  function homeSections(){
    return SECTIONS.map(function(s){
      return Object.assign({}, s, {tools:s.tools.filter(function(t){ return t.home !== false && has(t.key); })});
    }).filter(function(s){ return s.tools.length; });
  }

  // Replace the whole page with a "no access" notice.
  function block(){
    document.title = "No access — Kiru Energy";
    document.body.innerHTML =
      '<div style="min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px;background:#f4f7fb;font-family:system-ui,-apple-system,Segoe UI,sans-serif">' +
        '<div style="max-width:420px;text-align:center;background:#fff;border:1px solid #e3e9f1;border-radius:14px;padding:32px 28px;color:#021431">' +
          '<div style="font-size:1.15rem;font-weight:800;margin-bottom:8px">You don\'t have access to this page</div>' +
          '<div style="font-size:.9rem;line-height:1.55;color:#56657a;margin-bottom:20px">If you need this tool for your work, ask Benedict Okpala to switch it on for you.</div>' +
          '<a href="index.html" style="display:inline-block;background:#021431;color:#fff;text-decoration:none;font-weight:700;font-size:.85rem;padding:10px 20px;border-radius:9px">Back to Kiru Workspace</a>' +
        '</div>' +
      '</div>';
  }

  // For tool pages: true if the signed-in person may use this tool, otherwise shows the notice.
  async function guard(SB, user, key){
    await load(SB, user);
    if(has(key)) return true;
    block();
    return false;
  }

  window.KiruAccess = {sections:SECTIONS, load:load, has:has, guard:guard, block:block, homeSections:homeSections, isAdmin:isAdmin, current:function(){ return me; }};
})();
