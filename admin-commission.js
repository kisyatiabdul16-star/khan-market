(() => {
  "use strict";
  const panel = document.getElementById("admin-commission-panel");
  const nav = document.getElementById("admin-commission-nav");
  if (!panel || !nav || typeof supabaseClient === "undefined") return;
  const text = {
    sw: { intro:"Simamia viwango vya commission vya jukwaa na kagua historia ya mabadiliko.", refresh:"Onyesha upya", edit:"Badilisha kiwango cha commission", currency:"Sarafu", rate:"Kiwango cha commission (%)", reason:"Sababu ya mabadiliko", save:"Hifadhi kiwango", history:"Historia ya mabadiliko", loading:"Inapakia...", denied:"Sehemu hii ni ya wasimamizi walioidhinishwa pekee.", loadError:"Imeshindikana kupakia: ", saved:"Kiwango kimehifadhiwa.", unchanged:"Kiwango hakijabadilika.", saveError:"Imeshindikana kuhifadhi: ", empty:"Bado hakuna mabadiliko.", old:"Kabla", next:"Baada", version:"Toleo", date:"Tarehe", why:"Sababu", confirm:"Una uhakika unataka kubadilisha kiwango hiki?" },
    en: { intro:"Manage platform commission rates and review the audit history.", refresh:"Refresh", edit:"Update commission rate", currency:"Currency", rate:"Commission rate (%)", reason:"Reason for change", save:"Save rate", history:"Change history", loading:"Loading...", denied:"This area is for authorized administrators only.", loadError:"Could not load: ", saved:"Commission rate saved.", unchanged:"The rate was not changed.", saveError:"Could not save: ", empty:"No changes yet.", old:"Previous", next:"New", version:"Version", date:"Date", why:"Reason", confirm:"Are you sure you want to change this rate?" },
    fr: { intro:"Gérez les taux de commission et consultez l’historique.", refresh:"Actualiser", edit:"Modifier le taux", currency:"Devise", rate:"Taux de commission (%)", reason:"Motif du changement", save:"Enregistrer", history:"Historique", loading:"Chargement...", denied:"Réservé aux administrateurs autorisés.", loadError:"Chargement impossible : ", saved:"Taux enregistré.", unchanged:"Le taux n’a pas changé.", saveError:"Enregistrement impossible : ", empty:"Aucun changement.", old:"Ancien", next:"Nouveau", version:"Version", date:"Date", why:"Motif", confirm:"Confirmer la modification de ce taux ?" },
    ar: { intro:"إدارة نسب عمولة المنصة ومراجعة سجل التغييرات.", refresh:"تحديث", edit:"تعديل نسبة العمولة", currency:"العملة", rate:"نسبة العمولة (%)", reason:"سبب التغيير", save:"حفظ النسبة", history:"سجل التغييرات", loading:"جارٍ التحميل...", denied:"هذا القسم للمشرفين المصرح لهم فقط.", loadError:"تعذر التحميل: ", saved:"تم حفظ النسبة.", unchanged:"لم تتغير النسبة.", saveError:"تعذر الحفظ: ", empty:"لا توجد تغييرات.", old:"السابق", next:"الجديد", version:"الإصدار", date:"التاريخ", why:"السبب", confirm:"هل تريد بالتأكيد تغيير هذه النسبة؟" }
  };
  const activeLanguage = () => (typeof currentLanguage !== "undefined" ? currentLanguage : "sw");
  const t = key => (text[activeLanguage()] || text.sw)[key] || text.en[key] || key;
  const $ = id => document.getElementById(id);
  let isAdmin = false;
  let configs = [];
  const say = value => { $("admin-commission-message").textContent = value || ""; };
  const fmt = value => Number(value).toLocaleString((typeof currentLanguage !== "undefined" ? currentLanguage : "sw"), { maximumFractionDigits: 4 }) + "%";
  function localize() {
    $("admin-commission-intro").textContent=t("intro"); $("admin-commission-refresh").textContent=t("refresh");
    $("admin-commission-edit-title").textContent=t("edit"); $("admin-commission-history-title").textContent=t("history");
    $("admin-commission-save").textContent=t("save");
    [["admin-commission-currency","currency"],["admin-commission-rate","rate"],["admin-commission-reason","reason"]].forEach(([id,key])=>{const label=document.querySelector('label[for="'+id+'"]');if(label)label.textContent=t(key);});
    if(isAdmin) renderConfigs();
  }
  function renderConfigs() {
    const box=$("admin-commission-config-list"), select=$("admin-commission-currency");
    box.replaceChildren(); const selected=select.value; select.replaceChildren();
    configs.forEach(row=>{
      const card=document.createElement("article"); card.className="seller-card";
      const title=document.createElement("strong"); title.textContent=row.currency+" · "+fmt(row.rate_percent);
      const meta=document.createElement("p"); meta.textContent=t("version")+" "+row.version+" · "+(row.updated_at?new Date(row.updated_at).toLocaleString((typeof currentLanguage !== "undefined" ? currentLanguage : "sw")):"—");
      card.append(title,meta); box.appendChild(card);
      const option=document.createElement("option"); option.value=row.currency; option.textContent=row.currency; select.appendChild(option);
    });
    if(configs.some(x=>x.currency===selected)) select.value=selected;
    else if(configs.length) select.value=configs[0].currency;
    const active=configs.find(x=>x.currency===select.value); if(active) $("admin-commission-rate").value=active.rate_percent;
  }
  function renderHistory(rows) {
    const box=$("admin-commission-history"); box.replaceChildren();
    if(!rows || !rows.length){const p=document.createElement("p");p.textContent=t("empty");box.appendChild(p);return;}
    rows.forEach(row=>{
      const card=document.createElement("article");card.className="seller-card";
      const heading=document.createElement("strong");heading.textContent=row.currency+" · "+fmt(row.old_rate_percent)+" → "+fmt(row.new_rate_percent);
      const details=document.createElement("p");details.textContent=t("version")+" "+row.old_version+" → "+row.new_version+" · "+(row.changed_at?new Date(row.changed_at).toLocaleString((typeof currentLanguage !== "undefined" ? currentLanguage : "sw")):"—");
      const reason=document.createElement("p");reason.textContent=t("why")+": "+(row.reason||"—");
      card.append(heading,details,reason);box.appendChild(card);
    });
  }
  async function refresh() {
    const result=await supabaseClient.rpc("admin_get_commission_config");
    if(result.error || !Array.isArray(result.data)){isAdmin=false;nav.hidden=true;panel.hidden=true;return;}
    isAdmin=true;nav.hidden=false;panel.hidden=false;configs=result.data;renderConfigs();say("");
    const currency=$("admin-commission-currency").value || "TZS";
    const history=await supabaseClient.rpc("admin_get_commission_history",{p_currency:currency,p_limit:25});
    if(history.error){say(t("loadError")+history.error.message);renderHistory([]);return;}
    renderHistory(history.data || []);
  }
  $("admin-commission-refresh").addEventListener("click",refresh);
  $("admin-commission-currency").addEventListener("change",async event=>{
    const row=configs.find(x=>x.currency===event.target.value);if(row)$("admin-commission-rate").value=row.rate_percent;
    if(!isAdmin)return;const result=await supabaseClient.rpc("admin_get_commission_history",{p_currency:event.target.value,p_limit:25});
    if(result.error){say(t("loadError")+result.error.message);return;}renderHistory(result.data||[]);
  });
  $("admin-commission-rate-form").addEventListener("submit",async event=>{
    event.preventDefault();if(!isAdmin)return;
    const currency=$("admin-commission-currency").value,rate=Number($("admin-commission-rate").value),reason=$("admin-commission-reason").value.trim();
    if(!currency || !Number.isFinite(rate) || rate<0 || rate>=100){say(t("saveError")+"Rate must be at least 0 and below 100.");return;}
    if(!window.confirm(t("confirm")))return;
    const button=$("admin-commission-save");button.disabled=true;say(t("loading"));
    const result=await supabaseClient.rpc("admin_set_commission_rate",{p_currency:currency,p_rate_percent:rate,p_reason:reason||null});
    button.disabled=false;if(result.error){say(t("saveError")+result.error.message);return;}
    say(result.data && result.data.changed ? t("saved") : t("unchanged"));await refresh();
  });
  supabaseClient.auth.onAuthStateChange((_event,session)=>{
    if(!session || !session.user){isAdmin=false;nav.hidden=true;panel.hidden=true;return;}
    window.setTimeout(refresh,0);
  });
  window.khanLocalizeCommissionAdmin=localize;
  window.khanRefreshCommissionAdmin=refresh;
  localize();
  supabaseClient.auth.getSession().then(({data,error})=>{if(!error && data && data.session && data.session.user)refresh();});
  window.addEventListener("hashchange",()=>{if(location.hash==="#admin-commission-panel" && isAdmin)refresh();});
})();