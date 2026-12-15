(function(){
  const byId=id=>document.getElementById(id);
  const language=()=>typeof currentLanguage!=="undefined"&&currentLanguage==="sw";
  const words=()=>language()?{
    title:"Bei za usafirishaji",note:"Weka gharama ya mteja, malipo ya mshirika na kamisheni ya Khan ya usafirishaji. Nukuu si ukusanyaji wa malipo.",
    name:"Jina la kanuni",save:"Hifadhi kanuni ya bei",loading:"Inapakia...",saved:"Kanuni imehifadhiwa.",
    emptyRules:"Hakuna kanuni za bei bado.",emptyQuotes:"Hakuna nukuu za delivery bado.",
    loadError:"Imeshindikana kupakia bei: ",saveError:"Imeshindikana kuhifadhi: ",
    invalid:"Hakikisha kiasi ni sahihi na malipo ya mshirika hayazidi gharama ya mteja.",
    any:"Mshirika yeyote aliye hai",quoteOnly:"Nukuu tu — malipo hayajakusanywa.",deactivate:"Zima kanuni",activate:"Washa kanuni",confirmDeactivate:"Unataka kuzima kanuni hii ya bei?",confirmActivate:"Unataka kuwasha tena kanuni hii ya bei?",history:"Hakuna historia ya mabadiliko bado.",created:"Imeundwa",activated:"Imewashwa",deactivated:"Imezimwa"
  }:{
    title:"Delivery pricing rules",note:"Set the customer delivery charge, partner payable and Khan delivery commission. Quotes are not payment collection.",
    name:"Rule name",save:"Save pricing rule",loading:"Loading...",saved:"Pricing rule saved.",
    emptyRules:"No pricing rules yet.",emptyQuotes:"No delivery quotes yet.",
    loadError:"Could not load pricing: ",saveError:"Could not save: ",
    invalid:"Enter valid amounts; partner payable cannot exceed the customer charge.",
    any:"Any active partner",quoteOnly:"Quote only — payment has not been collected.",deactivate:"Deactivate rule",activate:"Activate rule",confirmDeactivate:"Deactivate this pricing rule?",confirmActivate:"Reactivate this pricing rule?",history:"No pricing rule changes recorded yet.",created:"Created",activated:"Activated",deactivated:"Deactivated"
  };
  function money(value,currency){return new Intl.NumberFormat("en-US",{style:"currency",currency:currency||"TZS",maximumFractionDigits:2}).format(Number(value||0));}
  function add(parent,tag,value){const el=document.createElement(tag);el.textContent=value==null?"":String(value);parent.appendChild(el);return el;}
  function updateCommission(){
    const customer=Number(byId("delivery-pricing-customer")?.value);
    const payable=Number(byId("delivery-pricing-partner-payable")?.value);
    const output=byId("delivery-pricing-commission");
    if(output)output.value=Number.isFinite(customer)&&Number.isFinite(payable)?Math.max(0,customer-payable).toFixed(2):"";
  }
  async function loadOverview(){
    const panel=byId("seller-delivery-pricing");
    const storeId=byId("seller-store-select")?.value;
    const role=typeof sellerCurrentStoreRole!=="undefined"?sellerCurrentStoreRole:"";
    const canManage=["owner","inventory_manager"].includes(role);
    if(!panel)return;
    panel.hidden=!storeId||!canManage;
    if(panel.hidden)return;
    const rulesBox=byId("delivery-pricing-rules"),quotesBox=byId("delivery-pricing-quotes");
    rulesBox.textContent=words().loading;quotesBox.textContent=words().loading;
    const {data,error}=await supabaseClient.rpc("seller_get_delivery_pricing_overview",{p_store_id:storeId});
    if(error){rulesBox.textContent=words().loadError+error.message;quotesBox.textContent="";return;}
    const rules=Array.isArray(data?.rules)?data.rules:[];
    const quotes=Array.isArray(data?.quotes)?data.quotes:[];
    const partnerSelect=byId("delivery-pricing-partner");
    const selected=partnerSelect.value;
    partnerSelect.replaceChildren();
    const any=document.createElement("option");any.value="";any.textContent=words().any;partnerSelect.appendChild(any);
    const partners=await supabaseClient.rpc("seller_get_delivery_partners",{p_store_id:storeId});
    if(!partners.error)(partners.data||[]).filter(p=>p.is_active).forEach(p=>{const o=document.createElement("option");o.value=p.id;o.textContent=p.display_name;partnerSelect.appendChild(o);});
    if([...partnerSelect.options].some(o=>o.value===selected))partnerSelect.value=selected;
    rulesBox.replaceChildren();
    if(!rules.length)add(rulesBox,"p",words().emptyRules);
    rules.forEach(rule=>{
      const card=add(rulesBox,"article","");card.className="seller-delivery-card";
      add(card,"strong",rule.rule_name+" · "+rule.currency);
      add(card,"p","Customer: "+money(rule.customer_charge,rule.currency));
      add(card,"p","Partner: "+money(rule.partner_payable,rule.currency));
      add(card,"p","Khan delivery commission: "+money(rule.platform_commission,rule.currency));
      add(card,"p",(rule.partner_name||words().any)+" · v"+rule.version+" · "+(rule.is_active?"Active":"Inactive"));
      const toggle=add(card,"button",rule.is_active?words().deactivate:words().activate);
      toggle.type="button";toggle.className="seller-button";toggle.dataset.pricingRuleToggle="true";
      toggle.addEventListener("click",async()=>{
        const promptText=rule.is_active?words().confirmDeactivate:words().confirmActivate;
        if(!confirm(promptText))return;
        toggle.disabled=true;
        try{
          const {data:result,error:toggleError}=await supabaseClient.rpc("seller_set_delivery_pricing_rule_active",{
            p_rule_id:rule.id,p_is_active:!rule.is_active
          });
          if(toggleError)throw toggleError;
          if(result?.success!==true||result.rule_id!==rule.id)throw new Error("DELIVERY_PRICING_RULE_UPDATE_NOT_CONFIRMED");
          await loadOverview();
        }catch(e){alert(words().saveError+(e.message||""));toggle.disabled=false;}
      });
    });
    const eventsBox=byId("delivery-pricing-events");
    if(eventsBox){
      const events=Array.isArray(data?.rule_events)?data.rule_events:[];
      eventsBox.replaceChildren();
      if(!events.length)add(eventsBox,"p",words().history);
      events.forEach(event=>{
        const card=add(eventsBox,"article","");
        card.className="seller-delivery-card";
        const name=event.after_state?.rule_name||event.before_state?.rule_name||"Delivery pricing";
        const type=words()[event.event_type]||event.event_type;
        add(card,"strong",name+" · "+type);
        add(card,"small",new Date(event.created_at).toLocaleString());
      });
    }
    quotesBox.replaceChildren();
    if(!quotes.length)add(quotesBox,"p",words().emptyQuotes);
    document.querySelectorAll("#seller-delivery-list .seller-delivery-card[data-delivery-id]").forEach(card=>{
      if(!["planned","assigned"].includes(card.dataset.deliveryStatus)||card.querySelector("[data-pricing-quote-action]"))return;
      const eligible=rules.filter(r=>r.is_active&&(!r.partner_id||r.partner_id===card.dataset.deliveryPartnerId));
      if(!eligible.length)return;
      const row=add(card,"div","");row.className="seller-delivery-fields";
      const select=document.createElement("select");
      eligible.forEach(rule=>{const option=document.createElement("option");option.value=rule.id;option.textContent=rule.rule_name+" · "+money(rule.customer_charge,rule.currency);select.appendChild(option);});
      const button=add(row,"button","Create delivery quote");button.type="button";button.className="seller-button";button.dataset.pricingQuoteAction="true";
      button.addEventListener("click",async()=>{
        button.disabled=true;
        try{
          const {error:quoteError}=await supabaseClient.rpc("seller_quote_order_delivery",{
            p_store_id:storeId,p_delivery_id:card.dataset.deliveryId,p_rule_id:select.value,p_request_id:crypto.randomUUID()
          });
          if(quoteError)throw quoteError;
          await loadOverview();
        }catch(e){alert(words().saveError+(e.message||""));button.disabled=false;}
      });
      row.append(select,button);
    });
    quotes.forEach(q=>{
      const card=add(quotesBox,"article","");card.className="seller-delivery-card";
      add(card,"strong","Order #"+q.order_id+" · "+(q.partner_name||"—"));
      add(card,"p","Status: "+q.delivery_status+" · "+q.rule_name+" v"+q.pricing_rule_version);
      add(card,"p","Customer charge: "+money(q.customer_charge,q.currency));
      add(card,"p","Partner payable: "+money(q.partner_payable,q.currency));
      add(card,"p","Khan delivery commission: "+money(q.platform_commission,q.currency));
      add(card,"small",words().quoteOnly);
    });
  }
  async function saveRule(event){
    event.preventDefault();
    const storeId=byId("seller-store-select")?.value;
    const name=byId("delivery-pricing-name").value.trim();
    const customer=Number(byId("delivery-pricing-customer").value);
    const payable=Number(byId("delivery-pricing-partner-payable").value);
    const commission=Number((customer-payable).toFixed(2));
    const message=byId("delivery-pricing-message"),button=byId("delivery-pricing-save");
    if(!storeId||!name||!Number.isFinite(customer)||!Number.isFinite(payable)||customer<0||payable<0||payable>customer||commission<0){
      message.textContent=words().invalid;return;
    }
    if(!globalThis.crypto?.randomUUID){message.textContent="Secure request ID unavailable.";return;}
    button.disabled=true;message.textContent=words().loading;
    try{
      const {error}=await supabaseClient.rpc("seller_create_delivery_pricing_rule",{
        p_store_id:storeId,p_request_id:crypto.randomUUID(),p_rule_name:name,p_currency:"TZS",
        p_customer_charge:customer,p_partner_payable:payable,p_platform_commission:commission,
        p_partner_id:byId("delivery-pricing-partner").value||null
      });
      if(error)throw error;
      message.textContent=words().saved;
      byId("seller-delivery-pricing-form").reset();updateCommission();
      await loadOverview();
    }catch(error){message.textContent=words().saveError+(error.message||"");}
    finally{button.disabled=false;}
  }
  function init(){
    const form=byId("seller-delivery-pricing-form");
    if(!form||form.dataset.bound==="true")return;
    form.dataset.bound="true";
    ["delivery-pricing-customer","delivery-pricing-partner-payable"].forEach(id=>byId(id)?.addEventListener("input",updateCommission));
    form.addEventListener("submit",saveRule);
    const original=window.loadSellerDeliveryPanel;
    if(typeof original==="function"&&!original.__pricingWrapped){
      const wrapped=async function(){await original.apply(this,arguments);await loadOverview();};
      wrapped.__pricingWrapped=true;window.loadSellerDeliveryPanel=wrapped;
    }
    byId("seller-store-select")?.addEventListener("change",loadOverview);
    byId("seller-delivery-refresh")?.addEventListener("click",()=>loadOverview());
    updateCommission();
  }
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init);else init();
  window.khanLoadDeliveryPricingOverview=loadOverview;
})();