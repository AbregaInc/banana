import { kit } from "./kit.js";
import { core, zones, sheetPart, bookPart, managePart, confirmedPart, codePart, forgetPart } from "./client.js";

const body = (fn) => { const s = fn.toString(); return s.slice(s.indexOf("{") + 1, s.lastIndexOf("}")); };

export const PARTS = {
  profile: [core, zones],
  times: [core, zones, sheetPart, bookPart],
  manage: [core, zones, sheetPart, managePart],
  confirmed: [core, confirmedPart],
  cancelled: [core],
  code: [core, codePart],
  forget: [core, forgetPart],
};

const page = (parts) => `(function(K,D){${parts.map(body).join("\n")}})((${kit.toString()})(),JSON.parse(document.getElementById("bk").textContent));`;

const HEAD = `(function(){var d=document.documentElement;d.classList.add("js");try{
var o=Intl.DateTimeFormat().resolvedOptions(),z=null;try{z=localStorage.getItem("bk.zone")}catch(e){}
if(d.dataset.z&&((z||o.timeZone)!==d.dataset.z||o.locale!==d.dataset.l))d.classList.add("rz")}catch(e){}})()`;

export function sources() {
  const out = { HEAD, KIT: `globalThis.__kit=(${kit.toString()});` };
  for (const [name, parts] of Object.entries(PARTS)) out[name] = page(parts);
  return out;
}
