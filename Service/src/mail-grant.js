import {googleCapabilities,featureAllowed} from './feature-access.js';
export async function mailLink(deps,account,email) {
 return await deps.db.first("SELECT * FROM google_links WHERE account_id=? AND email=? AND status<>'unlinked'",account,email.toLowerCase())??null;
}
export async function mailWriteLink(deps,account,email) {
 if(!await featureAllowed(deps,account,'email'))return null;
 const link=await mailLink(deps,account,email);
 if(!link||!googleCapabilities({...link,has_token:Boolean(link.refresh_token)}).mailModify)return null;
 return link;
}
