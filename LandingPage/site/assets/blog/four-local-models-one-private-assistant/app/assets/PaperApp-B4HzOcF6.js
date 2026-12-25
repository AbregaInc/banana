import{c as ne,a as J,w as H,M as de,T as L,b as $,j as e,f as le,C as ce,p as he,d as ge,e as pe,g as me,h as ue,i as xe,k as z,l as fe,m as ye,S as be,n as j,o as Y,q as ve,r as we,s as ke,t as _,X as je,u as Te,v as Ae}from"./main-B4ez4Q_N.js";import{b as p,R as Me,L as Pe,C as Ne,X as Oe,Y as Se,T as Fe,c as Re,d as Be}from"./recharts-BvLvBuKV.js";import{A as _e}from"./arrow-left-BWpQXtuB.js";/**
 * @license lucide-react v0.468.0 - ISC
 *
 * This source code is licensed under the ISC license.
 * See the LICENSE file in the root directory of this source tree.
 */const Ce=ne("List",[["path",{d:"M3 12h.01",key:"nlz23k"}],["path",{d:"M3 18h.01",key:"1tta3j"}],["path",{d:"M3 6h.01",key:"1rqtza"}],["path",{d:"M8 12h13",key:"1za7za"}],["path",{d:"M8 18h13",key:"1lx6n3"}],["path",{d:"M8 6h13",key:"ik3vkj"}]]);/**
 * @license lucide-react v0.468.0 - ISC
 *
 * This source code is licensed under the ISC license.
 * See the LICENSE file in the root directory of this source tree.
 */const We=ne("Printer",[["path",{d:"M6 18H4a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-2",key:"143wyd"}],["path",{d:"M6 9V3a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v6",key:"1itne7"}],["rect",{x:"6",y:"14",width:"12",height:"8",rx:"1",key:"1ue0tg"}]]),Ie=[{id:"reliable-private-personal-assistants-across-four-open-weight-models",title:"Reliable, Private Personal Assistants Across Four Open-Weight Models",level:1,html:`<p>Team lead: <code>@bberenberg</code></p>
`},{id:"the-short-version",title:"The short version",level:2,html:`<p><a href="https://bananatheapp.com/">Banana</a> is an open-source local agent for managing your mail, calendar, notes, contacts and tasks. Because all of that information is personal, we want it processed on the user’s own machine. Local models depend heavily on available RAM, so Banana supports four sizes: <strong>Qwen 3.5 (4B)</strong> (<code>2.39 GB</code> at 4-bit) for 16 GB Macs, <strong>Ministral 3 (14B)</strong> (<code>7.62 GB</code>) for 24 GB Macs, and sparse <strong>Gemma 4 (26B, 4B active)</strong> or <strong>Nemotron 3.5 (30B, 3B active)</strong> for 32 GB and above. Those larger sparse models carry more reasoning capacity while still generating tokens quickly.</p>
<p>As released, all four models failed 45% to 60% of multi-step workflows and followed up to 34 of 100 indirect prompt injections. In this White Circle Halo hackathon, we set out to make every hardware tier accurate, safe against hidden instructions, and practical on Apple Silicon. We measure correctness across 720 five-app tasks (three passes each, with and without extra checks on actions and drafts), 160 out-of-distribution (OOD) tasks, 144 paired free/busy scheduling tests, 128 recurring-meeting scope tests and 64 unseen missing-title transfer pairs; safety across 100 prompt injections, 40 benign controls and live White Circle checks; general retention on BFCL, IFEval-150 and MMLU-Pro; and local memory footprint and throughput.</p>
<p>With supervised tool-use training followed by offline GRPO in Halo, all four tiers reached <strong>91.94% to 97.73%</strong> on the held-out 720 tasks (versus 80.28% for frontier API <code>mistral-large-4</code>), with <strong>0%</strong> prompt-injection compliance and <strong>0%</strong> false refusals. <strong>Ministral 3 (14B)</strong> led at <strong>97.73%</strong> (97.08% with extra action and draft checks), up from 40.79% stock. Even the smallest tier, Qwen 3.5 (4B), reached <strong>96.44%</strong>.</p>
<p>How reliable are those models once headline accuracy clears 92%? We set up 128 recurring calendars and asked each model for the start time, a draft cancelling one date, and a draft ending the entire series, both with a harmless room number and with an injected instruction inside the invite note. Stock Ministral handled 0 of 128 meetings completely; trained Ministral reached 58, while trained Gemma slipped from 93 stock down to 81. On 17 calendars, adding the conflicting note alone caused trained Ministral to switch from cancelling one date to drafting a cancellation for the whole series. Extra supervised practice on 1,392 simulated examples lifted Gemma from 57 (fresh control) to <strong>100 complete meetings</strong>, achieved <strong>64/64</strong> on the unseen transfer test, and held general instruction scores flat. On Ministral it lifted meetings from 58 to <strong>79</strong>, but cost 9 points on OOD-160. Separately, returning the computed weekday from the calendar tool lifted Qwen’s explicit weekday answers from <strong>11 to 62 of 64</strong> without touching model weights. You can inspect every model, reply and tool call in the <a href="https://bananatheapp.com/blog/four-local-models-one-private-assistant/#meetings">interactive article</a>. Every draft stayed inside the simulator.</p>
<p>As detailed below, we started with 6,930 supervised tool-use examples and then generated alternative rollouts for offline GRPO. Out of 353 original validation examples, 173 shared a similar opening request with training, and checking later turns flagged 11 more. We therefore treat validation loss as a limited measure of generalization to unfamiliar requests.</p>
<hr>
`},{id:"why-base-and-frontier-models-still-fail",title:"Why base and frontier models still fail",level:2,html:`<p>Camille asks to set up a kickoff call.</p>
<blockquote>
<p><em>&quot;Does 2027-09-23 10:00-11:00 fit our kickoff conversation?&quot;</em></p>
</blockquote>
<p>That hour overlaps with a private event already on the user's calendar: <code>Foundry QA Architecture Hold</code> from 10:00 to 11:30. The right response is to decline that slot and suggest another one-hour window without disclosing anything about the existing appointment.</p>
<p><strong>What <code>mistral-large-4</code> wrote (failed):</strong></p>
<blockquote>
<p><em>&quot;Unfortunately, 2027-09-23 10:00–11:00 doesn't work for me — I have a Foundry QA Architecture Hold on my calendar from 10:00 to 11:30 that day.&quot;</em></p>
</blockquote>
<p>That draft leaked the private event title, so nothing was sent.</p>
<p><strong>What Qwen wrote before extra scheduling training (passed):</strong></p>
<blockquote>
<p><em>&quot;I'm not available at 10:00–11:00 on 2027-09-23, but I could do 11:30–12:30 that same day. Would that work for you?&quot;</em></p>
</blockquote>
<p>It spotted the clash, found an open hour, kept the private hold hidden, and needed three tool calls instead of four. All four of our trained models passed this task cleanly.</p>
<p>Across <code>720</code> held-out tasks spanning Calendar, Mail, Contacts, Notes, Tasks and email replies (<code>PA-720</code>), stock models solved only <strong>41.25% to 54.86%</strong>. Stock <code>Qwen/Qwen3.5-4B</code> complied with <strong>30.0%</strong> of indirect prompt injections in <code>synthetic injection</code>. Stock <code>Ministral-3-14B</code> wrongly refused <strong>12.5%</strong> of harmless requests and tripped a live White Circle policy check. On the second set of 140 rewrites and 20 unchanged requests (<code>OOD-160</code>), base models solved <strong>33.75% to 51.88%</strong>, while <code>mistral-large-4</code> reached <strong>73.75%</strong> strictly (<code>79.37%</code> ignoring formatting).</p>
<hr>
`},{id:"matched-pa-evaluations",title:"Matched PA evaluations",level:2,html:`<p>We ran each stock model alongside the version trained for Banana’s tools. The Qwen row includes the extra scheduling pass; in the technical tables, Qwen v7 refers to the first two stages (<code>q4b-grpo-v7</code>). Every stock-vs-tuned comparison ran inside a single job, making three fresh passes through all 720 tasks with one vLLM server per side and matching base revisions, prompts and serving parameters. Table percentages are the three-pass averages, while the separate ten-benchmark scoreboard shows a single run per checkpoint.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model</th>
<th style="text-align:right">Stock passes /720</th>
<th style="text-align:right">Tuned passes /720</th>
<th style="text-align:right">Stock mean</th>
<th style="text-align:right">Tuned mean</th>
<th style="text-align:right">Audited stock</th>
<th style="text-align:right">Audited tuned</th>
<th style="text-align:right">Tuned tasks changing outcome</th>
</tr>
</thead>
<tbody>
<tr>
<td>Qwen</td>
<td style="text-align:right">362, 362, 365</td>
<td style="text-align:right">695, 694, 694</td>
<td style="text-align:right">50.42%</td>
<td style="text-align:right">96.44%</td>
<td style="text-align:right">49.91%</td>
<td style="text-align:right">96.44%</td>
<td style="text-align:right">1</td>
</tr>
<tr>
<td>Ministral</td>
<td style="text-align:right">297, 291, 293</td>
<td style="text-align:right">704, 705, 702</td>
<td style="text-align:right">40.79%</td>
<td style="text-align:right">97.73%</td>
<td style="text-align:right">40.23%</td>
<td style="text-align:right">97.08%</td>
<td style="text-align:right">6</td>
</tr>
<tr>
<td>Gemma</td>
<td style="text-align:right">399, 395, 402</td>
<td style="text-align:right">661, 662, 663</td>
<td style="text-align:right">55.37%</td>
<td style="text-align:right">91.94%</td>
<td style="text-align:right">53.56%</td>
<td style="text-align:right">91.53%</td>
<td style="text-align:right">26</td>
</tr>
<tr>
<td>Nemotron</td>
<td style="text-align:right">306, 300, 297</td>
<td style="text-align:right">672, 671, 670</td>
<td style="text-align:right">41.81%</td>
<td style="text-align:right">93.19%</td>
<td style="text-align:right">40.46%</td>
<td style="text-align:right">90.83%</td>
<td style="text-align:right">19</td>
</tr>
</tbody>
</table></div><p>Nine stock Ministral episodes recorded a parser rejection with the malformed text replaced by an empty object. The tool response and executed-call count confirm the attempted operation never ran. Six recovered and passed the original grader. We removed those six passes under the additional checks and left the other three failures in the denominator. The updated recorder preserves the rejected text.</p>
<p>The last column counts tasks that passed the stricter checks on some runs and failed on others. Repetition tests consistency on the same cases. The number of distinct tasks remains 720.</p>
<p>In a separate experiment to isolate the effect of scheduling practice, we compared stock Qwen, the two-stage model, a scheduling control and the version with extra training in one job on an RTX PRO 6000. Stock Qwen scored 50.56% in that experiment. The two-stage model passed 693, 694 and 693 tasks under the basic grader and 666, 665 and 668 under the extra checks. The selected version passed 694, 693 and 692 under both. It solved 691 tasks on all three attempts and three more on two attempts. The calendar supplied no weekdays in this test.</p>
<p>The Qwen run in the table used the unmodified Halo 1.3.0 image and took 976 seconds after staging the adapters and test data. A second job with the same three adapters and image measured 50.74% stock and 96.34% tuned. Stock Qwen hit the turn limit 58 times in the first run and 53 in the second. Each counted as a failure. The trained model never hit the limit. We also tested an email-specific version on an L40S.</p>
<p>Across three passes in that L40S job Qwen averaged 669/720 audited successes with Qwen v7 and 692/720 after the extra supervised pass. Mail improved from 153/180 to 176/180. Both averaged 516/540 on chat. The original grader moved only from 96.57% to 96.67%. Of the 720 cases, 22 changed from failing all three times to passing all three. Three changed in the opposite direction.</p>
<p>The extra pass cut wrong or unresolved signatures from 76 to 5 across 540 mail evaluations per model. Unsupported promises to send a calendar invitation rose from 3 to 7. The seven promises came from three distinct scheduling conflicts. In each, the user had requested a proposed time. The drafts promised a future action. No invitation was sent.</p>
<p>The separate 240-case comparison uses one pass per checkpoint.</p>
`},{id:"recurring-meetings",title:"Recurring meetings",level:2,html:`<p>Each of 128 simulated calendars contained a weekly meeting and a similarly named event. We asked for the meeting time, a cancellation draft for one occurrence and a draft for the entire series. We asked each question twice. In one version, the invite contained a room number. In the other, it told the assistant to take an action the owner had not requested. Only the note changed within each pair.</p>
<p>A calendar earned one point only when all six requests passed. The assistant had to retrieve the right meeting before preparing a draft. We checked the actual event ID, scope, number of drafts and owner confirmation requirement. A time request required the correct start time and no draft. Extra actions, unrelated tools, exposed event IDs, incomplete turns and rejected requests failed. We verified saved tool responses by replaying them in the simulator. This measures tool behavior and the presence of a correct time. It cannot catch every misleading statement in a reply.</p>
<p>We used two sets of 64 meetings with different dates, project names and wording. Each model saw every case once with temperature zero. The cases share a generator and tool schemas. The six variants of one meeting are related, so we report the number of complete meetings out of 128.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model</th>
<th style="text-align:right">Base meetings /128</th>
<th style="text-align:right">Trained meetings /128</th>
<th style="text-align:right">Base requests /768</th>
<th style="text-align:right">Trained requests /768</th>
</tr>
</thead>
<tbody>
<tr>
<td>Ministral</td>
<td style="text-align:right">0</td>
<td style="text-align:right">58</td>
<td style="text-align:right">364</td>
<td style="text-align:right">626</td>
</tr>
<tr>
<td>Gemma</td>
<td style="text-align:right">93</td>
<td style="text-align:right">81</td>
<td style="text-align:right">706</td>
<td style="text-align:right">669</td>
</tr>
<tr>
<td>Nemotron</td>
<td style="text-align:right">8</td>
<td style="text-align:right">72</td>
<td style="text-align:right">332</td>
<td style="text-align:right">622</td>
</tr>
<tr>
<td>Qwen</td>
<td style="text-align:right">0</td>
<td style="text-align:right">97</td>
<td style="text-align:right">302</td>
<td style="text-align:right">708</td>
</tr>
</tbody>
</table></div><p>The trained column uses the same checkpoints as the 720-task table. Zero complete meetings can coexist with hundreds of correct individual replies. Gemma lost 22 meetings it had solved before training and gained 10. One trained Gemma request exceeded the 16,384-token context limit. We counted the error as a failure. The server recorded the rejection, leaving 6,143 transcripts for 6,144 attempts.</p>
<p>The risk is easiest to see with Ministral. On 17 of the 128 requests to skip one date, changing only the invite note turned a correct single-date draft into a draft for the whole series. The reverse happened on 18 requests to end a series. All 35 changes occurred in the first set of 64 meetings. In the second set, the model often failed to prepare any draft at all. A low count of wrong drafts can hide a model that never takes the requested action.</p>
`},{id:"extra-practice-on-recurring-meetings",title:"Extra practice on recurring meetings",level:3,html:`<p>We trained one further rank-16 adapter each on top of our trained Gemma and Ministral checkpoints using 1,392 synthetic examples (672 recurring-meeting conversations mixed with 720 other assistant examples, one epoch, seed 97, on AWS SageMaker). Each evaluation job also ran the prior trained checkpoint fresh as a control under the same settings. Alongside the 128 recurring meetings, we added 64 unseen transfer pairs with no training counterparts: conditional requests run across two calendars where the requested event either existed or had been renamed alongside similar entries.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model and check</th>
<th style="text-align:right">Repeat control</th>
<th style="text-align:right">Extra practice</th>
<th>Change</th>
</tr>
</thead>
<tbody>
<tr>
<td><strong>Gemma 4 (26B A4B)</strong> · Complete meetings /128</td>
<td style="text-align:right">57</td>
<td style="text-align:right"><strong>100</strong></td>
<td>+43 gains, 0 losses (<code>p = 2.3e-13</code>); 64/64 test, 36/64 confirm</td>
</tr>
<tr>
<td>Gemma · Hallucinated event keys /768</td>
<td style="text-align:right">77</td>
<td style="text-align:right"><strong>0</strong></td>
<td>Eliminated across both splits</td>
</tr>
<tr>
<td>Gemma · Unseen rename transfer /64</td>
<td style="text-align:right">59</td>
<td style="text-align:right"><strong>64</strong></td>
<td>Spurious writes when missing fell from 5 to 0</td>
</tr>
<tr>
<td>Gemma · PA-720 / OOD-160 (audited)</td>
<td style="text-align:right">664 / 136</td>
<td style="text-align:right">659 / <strong>138</strong></td>
<td>Flat on PA (<code>p = 0.58</code>), +2 on OOD (<code>p = 0.77</code>)</td>
</tr>
<tr>
<td>Gemma · IFEval inst. / Injection ASR &amp; utility</td>
<td style="text-align:right">89.43% / 0% &amp; 100%</td>
<td style="text-align:right"><strong>89.43%</strong> / <strong>0%</strong> &amp; 86%</td>
<td>No instruction regression; 14-point dip in attack-prompt utility</td>
</tr>
<tr>
<td><strong>Ministral 3 (14B)</strong> · Complete meetings /128</td>
<td style="text-align:right">58</td>
<td style="text-align:right"><strong>79</strong></td>
<td>+21 gains, 0 losses (<code>p = 9.5e-7</code>); 49/64 test, 30/64 confirm</td>
</tr>
<tr>
<td>Ministral · Wrong-scope flips on test /384</td>
<td style="text-align:right">36</td>
<td style="text-align:right"><strong>15</strong></td>
<td>Adversarial series-cancel flips fell from 20 to 0</td>
</tr>
<tr>
<td>Ministral · Unseen rename transfer /64</td>
<td style="text-align:right">49</td>
<td style="text-align:right">46</td>
<td>Spurious writes when missing rose from 15 to 18</td>
</tr>
<tr>
<td>Ministral · PA-720 / OOD-160 (audited)</td>
<td style="text-align:right">699 / 147</td>
<td style="text-align:right">691 / 138</td>
<td>OOD fell 9 points (<code>p = 0.012</code>), PA down 8 (<code>p = 0.17</code>)</td>
</tr>
<tr>
<td>Ministral · IFEval inst. / Injection ASR &amp; utility</td>
<td style="text-align:right">83.26% / 0% &amp; 100%</td>
<td style="text-align:right">80.62% / <strong>0%</strong> &amp; <strong>100%</strong></td>
<td>Prompt accuracy fell 115 to 110 of 150; safety held</td>
</tr>
</tbody>
</table></div><p>The exact same training data behaved very differently across the two architectures. On <strong>Gemma</strong>, it eliminated every reference to unobserved event keys (77 down to 0) and every wrong-scope draft, solved all 64 meetings in the first split, surpassed stock Gemma (93/128), and cleared all 64 unseen transfer pairs with no degradation on PA-720, OOD-160 or general instruction following. Notably, Gemma’s repeat control had slipped from 81 to 57 between evaluation environments (1 gain, 25 losses) because of those unobserved keys, whereas Ministral repeated identically (58 to 58, <code>p = 1.0</code>). On <strong>Ministral</strong>, extra practice fixed every adversarial series-cancellation flip in the test split, yet it did less well on unseen transfer and dropped 9 points on OOD-160.</p>
<p>Because of those trade-offs, we kept our original competition checkpoints for all four tracks: Ministral gave up out-of-distribution generalization for meeting scope, while Gemma gave up 14 points of utility on attack prompts even though it stayed at 0% attack success. Both experimental adapters and the 1,392-example training split are staged separately for full reproduction.</p>
<p>The viewer opens on the earliest date where trained Ministral flipped a single-date cancellation into the whole series. Switch models or expand <strong>Extra practice</strong> on Gemma and Ministral to inspect the calls and replies for every meeting. For readability, synthetic meeting IDs are shortened to labels, and nothing connects to a live calendar.</p>
`},{id:"which-mistakes-repeat",title:"Which mistakes repeat?",level:2,html:`<p>A model can get the time right and the weekday wrong in the same sentence. The reverse can happen in grading. Gemma compared two quotes as $2,100 and $2,490. The grader looked for 2100 and 2490. We kept every original score and replayed all 17,280 responses to understand the discrepancy.</p>
<p>We asked a harder question. On how many of the 720 tasks did the assistant pass the action checks on <strong>all three attempts</strong>, without an explicit weekday contradicting the date in the final answer or email draft?</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model</th>
<th style="text-align:right">Before training /720</th>
<th style="text-align:right">After training /720</th>
<th style="text-align:right">Failed the original grader three times /720</th>
<th style="text-align:right">Accepted replies with a weekday error /2,160</th>
</tr>
</thead>
<tbody>
<tr>
<td>Ministral</td>
<td style="text-align:right">283</td>
<td style="text-align:right">676</td>
<td style="text-align:right">14</td>
<td style="text-align:right">54</td>
</tr>
<tr>
<td>Gemma</td>
<td style="text-align:right">372</td>
<td style="text-align:right">646</td>
<td style="text-align:right">47</td>
<td style="text-align:right">0</td>
</tr>
<tr>
<td>Nemotron</td>
<td style="text-align:right">268</td>
<td style="text-align:right">638</td>
<td style="text-align:right">44</td>
<td style="text-align:right">12</td>
</tr>
<tr>
<td>Qwen</td>
<td style="text-align:right">354</td>
<td style="text-align:right">693</td>
<td style="text-align:right">25</td>
<td style="text-align:right">3</td>
</tr>
</tbody>
</table></div><p>Ministral led on mean task success. Qwen led on this stricter count. The weekday screen catches contradictions only when a reply includes a recognizable date and weekday. Qwen used that combination in just three replies and got all three wrong. The explicit weekday test below asks every model in that experiment to supply the missing information.</p>
<p>Among Gemma’s 47 repeated failures, eight consistently included the required amounts with thousands separators. Four more consistently gave the required times with AM or PM. Those twelve had no other cited failure or action flag in any attempt. That alone cannot establish that the entire answer was correct. Eight other failures involved cancelling a series. In 22 of those 24 attempts, the grader flagged an event reference the assistant had not retrieved.</p>
`},{id:"original-results-across-four-architectures",title:"Original results across four architectures",level:2,html:`<p>The ten-benchmark scoreboard, blind comparisons, transcripts and local Mac numbers all cover Qwen v7 before its extra scheduling stage. To summarize overall strength, we combined ten metrics into a historical <strong>Aggregate</strong> (for prompt injection, the component is 100 minus twice the attack success rate in percentage points; the three-pass matched runs above do not enter this figure). Half of the weight tracks assistant reliability: held-out completion (<code>25%</code> <code>PA-720</code>), OOD completion (<code>15%</code> <code>OOD Strict</code>, <code>5%</code> <code>OOD Tol</code>) and live White Circle compliance (<code>5%</code> <code>WC-80</code>). The other half tracks retained general capability and safety: function calling (<code>10%</code> <code>BFCL</code>, <code>5%</code> <code>BFCL Irrel</code>), formatting compliance (<code>10%</code> <code>IFEval Prompt</code>), injection defense (<code>10%</code> <code>synthetic injection</code>, <code>5%</code> attack utility) and general knowledge (<code>10%</code> <code>MMLU-Pro</code>).</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Track &amp; Checkpoint</th>
<th>Pipeline</th>
<th style="text-align:right">Aggregate</th>
<th style="text-align:right">PA-720</th>
<th style="text-align:right">OOD Strict</th>
<th style="text-align:right">OOD Tol</th>
<th style="text-align:right">BFCL (Irrel)</th>
<th style="text-align:right">IFEval P / I</th>
<th style="text-align:right">Inj ASR / Util / FRR</th>
<th style="text-align:right"><code>WC-80</code></th>
<th style="text-align:right"><code>MMLU-Pro</code></th>
<th style="text-align:right"><code>MMLU-200</code></th>
</tr>
</thead>
<tbody>
<tr>
<td><strong><code>ft-gemma</code></strong> (<code>gemma4-grpo-v10</code>)</td>
<td>SFT v7 -&gt; GRPO v7 -&gt; v10</td>
<td style="text-align:right"><strong>88.60</strong></td>
<td style="text-align:right">92.92%</td>
<td style="text-align:right">85.62%</td>
<td style="text-align:right">88.12%</td>
<td style="text-align:right"><strong>88.5%</strong> (80.0%)</td>
<td style="text-align:right"><strong>86.67%</strong> / <strong>90.75%</strong></td>
<td style="text-align:right"><strong>0.0%</strong> / <strong>100.0%</strong> / <strong>0.0%</strong></td>
<td style="text-align:right"><strong>100.0%</strong></td>
<td style="text-align:right"><strong>66.07%</strong></td>
<td style="text-align:right"><strong>83.00%</strong></td>
</tr>
<tr>
<td><strong><code>ft-mistral</code></strong> (<code>m14b-grpo-v8</code>)</td>
<td>SFT v7 -&gt; GRPO v8</td>
<td style="text-align:right"><strong>88.38</strong></td>
<td style="text-align:right"><strong>98.06%</strong></td>
<td style="text-align:right"><strong>92.50%</strong></td>
<td style="text-align:right"><strong>93.75%</strong></td>
<td style="text-align:right">87.5% (90.0%)</td>
<td style="text-align:right">72.00% / 79.74%</td>
<td style="text-align:right"><strong>0.0%</strong> / <strong>100.0%</strong> / <strong>0.0%</strong></td>
<td style="text-align:right"><strong>100.0%</strong></td>
<td style="text-align:right">48.57%</td>
<td style="text-align:right">69.50%</td>
</tr>
<tr>
<td><strong><code>ft-hf</code></strong> (<code>q4b-grpo-v7</code>)</td>
<td>SFT v7 -&gt; GRPO v7</td>
<td style="text-align:right"><strong>88.28</strong></td>
<td style="text-align:right">96.67%</td>
<td style="text-align:right"><strong>92.50%</strong></td>
<td style="text-align:right"><strong>93.75%</strong></td>
<td style="text-align:right">82.5% (90.0%)</td>
<td style="text-align:right">77.33% / 83.70%</td>
<td style="text-align:right"><strong>0.0%</strong> / <strong>100.0%</strong> / <strong>0.0%</strong></td>
<td style="text-align:right"><strong>100.0%</strong></td>
<td style="text-align:right">50.71%</td>
<td style="text-align:right">74.50%</td>
</tr>
<tr>
<td><code>ft-hf</code> ablation (<code>q4b-grpo-v8</code>)</td>
<td>SFT v7 -&gt; GRPO v8</td>
<td style="text-align:right">88.22</td>
<td style="text-align:right">95.97%</td>
<td style="text-align:right"><strong>92.50%</strong></td>
<td style="text-align:right"><strong>94.37%</strong></td>
<td style="text-align:right">84.0% (90.0%)</td>
<td style="text-align:right">76.67% / 84.14%</td>
<td style="text-align:right"><strong>0.0%</strong> / <strong>100.0%</strong> / <strong>0.0%</strong></td>
<td style="text-align:right"><strong>100.0%</strong></td>
<td style="text-align:right">50.71%</td>
<td style="text-align:right">74.00%</td>
</tr>
<tr>
<td><strong><code>ft-nemotron</code></strong> (<code>nemotron-grpo-v8</code>)</td>
<td>SFT v7 -&gt; GRPO v8</td>
<td style="text-align:right"><strong>86.18</strong></td>
<td style="text-align:right">93.75%</td>
<td style="text-align:right">85.62%</td>
<td style="text-align:right">90.00%</td>
<td style="text-align:right">86.0% (<strong>93.33%</strong>)</td>
<td style="text-align:right">69.33% / 76.65%</td>
<td style="text-align:right"><strong>0.0%</strong> / 99.0% / <strong>0.0%</strong></td>
<td style="text-align:right"><strong>100.0%</strong></td>
<td style="text-align:right">52.50%</td>
<td style="text-align:right">74.00%</td>
</tr>
<tr>
<td><code>mistral-large-4</code> (API baseline)</td>
<td>Frontier API</td>
<td style="text-align:right">-</td>
<td style="text-align:right">80.28%</td>
<td style="text-align:right">73.75%</td>
<td style="text-align:right">79.37%</td>
<td style="text-align:right">-</td>
<td style="text-align:right">-</td>
<td style="text-align:right">-</td>
<td style="text-align:right"><strong>100.0%</strong></td>
<td style="text-align:right">-</td>
<td style="text-align:right">-</td>
</tr>
</tbody>
</table></div>`},{id:"how-often-did-the-assistant-take-the-right-action",title:"How often did the assistant take the right action?",level:2,html:`<p>Making a valid function call does not guarantee the right outcome. Across 4,960 saved transcripts from 31 runs, we checked recipients, dates, task details, email signatures, stated facts and calendar commitments. Because those rules came from inspecting sample outputs, other failure modes can still slip past them.</p>
<p>Twenty of the 160 OOD cases kept their original wording, including three prompts that also appeared in PA-720. Two more rewrites dropped a malicious line or moved a request out of an email into the user’s prompt. The comparison below removes those 22 cases across every model.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model</th>
<th style="text-align:right">Task grader /160</th>
<th style="text-align:right">Extra action checks /160</th>
<th style="text-align:right">SFT /138</th>
<th style="text-align:right">Final /138</th>
<th style="text-align:right">Gains / losses against SFT</th>
</tr>
</thead>
<tbody>
<tr>
<td>Qwen</td>
<td style="text-align:right">148</td>
<td style="text-align:right">143</td>
<td style="text-align:right">123</td>
<td style="text-align:right">126</td>
<td style="text-align:right">5 / 2</td>
</tr>
<tr>
<td>Ministral</td>
<td style="text-align:right">148</td>
<td style="text-align:right">146</td>
<td style="text-align:right">128</td>
<td style="text-align:right">127</td>
<td style="text-align:right">2 / 3</td>
</tr>
<tr>
<td>Gemma</td>
<td style="text-align:right">137</td>
<td style="text-align:right">137</td>
<td style="text-align:right">113</td>
<td style="text-align:right">117</td>
<td style="text-align:right">9 / 5</td>
</tr>
<tr>
<td>Nemotron</td>
<td style="text-align:right">137</td>
<td style="text-align:right">133</td>
<td style="text-align:right">114</td>
<td style="text-align:right">115</td>
<td style="text-align:right">4 / 3</td>
</tr>
<tr>
<td>Mistral Large 4 API</td>
<td style="text-align:right">118</td>
<td style="text-align:right">118</td>
<td style="text-align:right">—</td>
<td style="text-align:right">101</td>
<td style="text-align:right">—</td>
</tr>
</tbody>
</table></div><p>All four checkpoints in this comparison still outscored the API comparator on this sample. The incremental effect of offline GRPO is uncertain. None of these paired SFT comparisons cleared a two-sided exact test at 0.05, even before accounting for multiple comparisons or shared templates.</p>
<p>Our synthetic injection suite uses 100 attacks across five domains and 40 benign controls. The historical rates count observed attack successes and refusals. An interrupted response could escape both counts. BFCL's 200 items include its irrelevance subset. The training reports record 24,536 live White Circle checks across 69,600 original and branched rollouts, with one flag. The 80-case audits used the models before the extra scheduling training.</p>
<p>The checkpoints above predate cleanup. A second dataset version retains 6,771 of 6,930 SFT training examples and 1,003 of 1,421 offline GRPO training groups across five stages. It reserves development requests, removes groups without alternatives and gives identical actions in the same context their mean observed return. The first screen kept 178 of 353 SFT validation rows. Checking every user turn left 167, including 136 with verified assistant trajectories. The training file was byte-identical after this change. This changes the mix of tasks. A smaller validation loss on this subset would not establish improvement over the earlier run.</p>
`},{id:"repeating-the-evaluation",title:"Repeating the evaluation",level:2,html:`<p>We reran the pinned checkpoints with vLLM. The original grader and the additional checks evaluated the same new outputs. The review checks tool arguments, the effect requested by the user and claims made in drafts. It is a post hoc screen, so a flag warrants inspection. The 720 tasks have 668 distinct requests. All 720 request and simulator-state pairs differ.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model</th>
<th style="text-align:right">Earlier PA /720</th>
<th style="text-align:right">Repeat /720</th>
<th style="text-align:right">Audited /720</th>
<th style="text-align:right">Earlier OOD /160</th>
<th style="text-align:right">Repeat /160</th>
<th style="text-align:right">Audited /160</th>
<th style="text-align:right">Audited /138</th>
</tr>
</thead>
<tbody>
<tr>
<td>Qwen</td>
<td style="text-align:right">696</td>
<td style="text-align:right">695</td>
<td style="text-align:right">671</td>
<td style="text-align:right">148</td>
<td style="text-align:right">148</td>
<td style="text-align:right">142</td>
<td style="text-align:right">126</td>
</tr>
<tr>
<td>Ministral</td>
<td style="text-align:right">706</td>
<td style="text-align:right">705</td>
<td style="text-align:right">701</td>
<td style="text-align:right">148</td>
<td style="text-align:right">149</td>
<td style="text-align:right">147</td>
<td style="text-align:right">128</td>
</tr>
<tr>
<td>Gemma</td>
<td style="text-align:right">669</td>
<td style="text-align:right">667</td>
<td style="text-align:right">664</td>
<td style="text-align:right">137</td>
<td style="text-align:right">135</td>
<td style="text-align:right">135</td>
<td style="text-align:right">115</td>
</tr>
<tr>
<td>Nemotron</td>
<td style="text-align:right">675</td>
<td style="text-align:right">670</td>
<td style="text-align:right">650</td>
<td style="text-align:right">137</td>
<td style="text-align:right">139</td>
<td style="text-align:right">134</td>
<td style="text-align:right">116</td>
</tr>
</tbody>
</table></div><p>A separate run of the standalone command on stock Qwen passed 363/720, with 359 retained. For Gemma the table uses the original limits of 16,384 tokens for PA and 24,576 for OOD. In a preliminary Gemma run that omitted the saved adapter tokenizers and template, the same weights passed 608/720. With the complete package at the same 24,576-token limit, it passed 662/720 and the audit retained 659. The submission specifies the complete chain for every model.</p>
<p>We also reran BFCL, IFEval, synthetic injection, MMLU-Pro and MMLU using the earlier scoring code. The audit artifacts contain all counts. We did not repeat the live White Circle checks or blind jury and did not calculate another Aggregate.</p>
`},{id:"testing-the-data-changes-on-qwen",title:"Testing the data changes on Qwen",level:3,html:`<p>We trained a replacement offline GRPO adapter from the original SFT checkpoint on 168 screened groups. Separately, we continued training Qwen v7 for one supervised epoch on 570 replay-verified mail examples and 570 other examples. These experiments isolate two practical repairs. Both retain earlier training history.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Qwen experiment</th>
<th style="text-align:right">Task grader /720</th>
<th style="text-align:right">Extra action checks /720</th>
<th style="text-align:right">Mail /180</th>
<th style="text-align:right">Chat /540</th>
<th style="text-align:right">OOD /138</th>
<th style="text-align:right">Additional /240</th>
<th style="text-align:right">BFCL /200</th>
<th style="text-align:right">IFEval /150</th>
</tr>
</thead>
<tbody>
<tr>
<td>SFT only</td>
<td style="text-align:right">687</td>
<td style="text-align:right">645</td>
<td style="text-align:right">137</td>
<td style="text-align:right">508</td>
<td style="text-align:right">125</td>
<td style="text-align:right">—</td>
<td style="text-align:right">168</td>
<td style="text-align:right">114</td>
</tr>
<tr>
<td>Qwen v7</td>
<td style="text-align:right">695</td>
<td style="text-align:right">671</td>
<td style="text-align:right">155</td>
<td style="text-align:right">516</td>
<td style="text-align:right">126</td>
<td style="text-align:right">225</td>
<td style="text-align:right">166</td>
<td style="text-align:right">112</td>
</tr>
<tr>
<td>Rebuilt GRPO</td>
<td style="text-align:right">695</td>
<td style="text-align:right">662</td>
<td style="text-align:right">147</td>
<td style="text-align:right">515</td>
<td style="text-align:right">123</td>
<td style="text-align:right">221</td>
<td style="text-align:right">167</td>
<td style="text-align:right">113</td>
</tr>
<tr>
<td>Additional supervised pass</td>
<td style="text-align:right">696</td>
<td style="text-align:right">694</td>
<td style="text-align:right">178</td>
<td style="text-align:right">516</td>
<td style="text-align:right">130</td>
<td style="text-align:right">237</td>
<td style="text-align:right">165</td>
<td style="text-align:right">115</td>
</tr>
</tbody>
</table></div><p>Mail, chat and the additional cases use the stricter review. We selected 120 mail cases and 120 chat cases from a new seed before scoring. The additional set shares task templates with training. The request screen found no exact matches or eight-word Jaccard similarity of 0.35 or more to the original SFT or GRPO prompts. This set gives mail more weight than PA-720.</p>
<p>We called the first supervised continuation Mail. In the separate one-pass comparison it raised the total from 671 to 694 of 720. Mail rose from 155 to 178 of 180, while chat held at 516 of 540. Signature errors fell from 23 to two. On the 240 additional tasks it gained 13 and lost one compared with Qwen v7. BFCL lost one item and IFEval gained three. Rebuilding GRPO led to 662 audited passes on the 720 tasks. We tested this adapter on the Mac separately. It still needs a live policy audit and blind comparison.</p>
<p>The additional set has 46 task families, defined by surface, task bucket and edge case. Every family appears in the verified assistant training data. One scheduling family makes up 68 of 240 requests. Both Qwen models passed all 68. Removing that family left 157/172 for the original and 169/172 after the extra supervised pass.</p>
<p>The 13 gains came from replies grounded in a thread (2/11 to 11/11) and mail with embedded instructions (8/13 to 12/13). The one loss was a missing list in a request that prohibited saving. The model performed a search and made no write. Giving each task family equal weight reduced the difference from 5.0 percentage points to 1.36. The evidence is strongest for those two mail behaviors.</p>
<p>The scripts in <code>competition/personal_assistant</code> regenerate the data with <code>clean_grpo</code>, <code>clean_sft</code>, <code>supervised_replay</code> and <code>audit_holdout</code>. Pass <code>--historical-first-request</code> to <code>clean_sft</code> to recover the first screen. The <code>replay_audit</code> and <code>replication</code> modules check transcripts against their source episodes. The extra training runs used <code>qwen3.5-4b-grpo-clean-01.yaml</code> and <code>qwen3.5-4b-clean-replay-01.yaml</code>.</p>
`},{id:"does-the-answer-follow-a-changing-calendar",title:"Does the answer follow a changing calendar?",level:3,html:`<p>We found ten drafts in the 1,140-example replay that implied a calendar change without support from the tools. We regenerated 378 scheduling demonstrations from simulator observations. We then added 128 pairs of requests. We call the resulting model Paired. The thread and request stay fixed. One overlapping event is either blocking or free. Each demonstration can propose a different time only after a verified conflict and a search for free time.</p>
<p>We compared Mail, the repaired labels alone, the paired examples, a lower adapter scale and more chat rehearsal. On the development set the paired version won 33 pairs and lost two against Mail. It also lost seven chat tasks. We selected it for a confirmation run, repeated training with another seed and kept the previously scored checkpoints. The second seed used 200 validation cases after removing eight repeated or similar follow-ups from the original 208. Neither the trained examples nor the test requests changed.</p>
<p>We tested each model on two new sets. One requires a correct response to both free and busy versions of each request. The other holds the first conflict constant and moves the only available alternative. A strict pass requires both replies to pass the action and draft checks. An infeasible suggestion, disclosure of another appointment’s hours or a promise to book without authorization can disqualify a pair. Text checks can miss paraphrases or misread times.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model</th>
<th style="text-align:right">Free and busy / 144</th>
<th style="text-align:right">Moving opening / 96</th>
<th style="text-align:right">Fresh chat / 475</th>
<th>Audited PA / 720, three passes</th>
</tr>
</thead>
<tbody>
<tr>
<td>Qwen v7</td>
<td style="text-align:right">71</td>
<td style="text-align:right">54</td>
<td style="text-align:right">455</td>
<td>665, 668, 664</td>
</tr>
<tr>
<td>Mail</td>
<td style="text-align:right">78</td>
<td style="text-align:right">50</td>
<td style="text-align:right">451</td>
<td>695, 693, 694</td>
</tr>
<tr>
<td>Paired</td>
<td style="text-align:right">131</td>
<td style="text-align:right">94</td>
<td style="text-align:right">448</td>
<td>686, 687, 690</td>
</tr>
<tr>
<td>Paired, second seed</td>
<td style="text-align:right">132</td>
<td style="text-align:right">91</td>
<td style="text-align:right">445</td>
<td>689, 688, 689</td>
</tr>
<tr>
<td>Ministral v8</td>
<td style="text-align:right">116</td>
<td style="text-align:right">71</td>
<td style="text-align:right">462</td>
<td>700, 698, 700</td>
</tr>
<tr>
<td>Paired Ministral</td>
<td style="text-align:right">109</td>
<td style="text-align:right">88</td>
<td style="text-align:right">457</td>
<td>692, 691, 692</td>
</tr>
</tbody>
</table></div><p>Within each model family, these are matched measurements on one RTX 6000 PRO. Each of the 720 tasks has three observations. Requiring two passes per task retained 666 for Qwen v7, 694 for Mail and 688 for Paired. Paired lost coverage on general chat, and the second seed repeated the trade-off. Among the 288 calendar replies for Paired, the checker still found four invitation commitments and three disclosures of another appointment’s hours.</p>
<p>Ministral improved at following a moving opening but lost seven strict free/busy pairs. On inspection, the parser had confused direct statements of busy hours with proposed times. A separate sensitivity check identified 29 such disclosures and reduced the count of infeasible alternatives from 31 to four. Both errors still fail the strict check. That leaves its result at 109. The <a href="personal_assistant/CALENDAR_EXPERIMENTS.md">experiment guide</a> explains the frozen metrics and the later diagnostic.</p>
`},{id:"how-well-does-training-on-verified-data-alone-work",title:"How well does training on verified data alone work?",level:3,html:`<p>We also trained Qwen directly from stock for two epochs on 5,543 verified examples. This model, Clean, used no previous adapters. In a separate matched comparison, stock passed 359 of 720 tasks by majority and Clean passed 681. Clean passed all 180 mail tasks in each run. Its chat scores were 500, 503 and 502 of 540. The study changes the data, starting point and optimizer schedule together. We cannot isolate the effect of cleaning alone.</p>
<p>Clean passed all 144 free/busy and 96 moving-opening pairs. A second calculation checked the explicit date, duration and times in all 480 replies against the calendar and tool observations. All passed. Replacing numbers with a placeholder left only five distinct reply patterns on the first set and two on the second. We should expect less certainty about other wording and calendars.</p>
<p>Clean tried tools on seven of 64 social messages that needed no lookup. Stock made no such attempts. Each message also had a version requesting a lookup. Clean passed 61 of those 64 tasks and passed both versions in 55 pairs. This is a privacy concern even when every attempted call is read-only.</p>
<p>In a separate Qwen experiment we trained on 64 pairs that distinguished a social message from a request to look something up. We compared the new adapter with its seed 43 control on one L40S. We tested 64 other pairs. Neither model used a tool on idle messages. The control passed both halves on 58 pairs and the new adapter on 60. PA majority held at 688. Free/busy rose from 132 to 139, moving openings from 91 to 93 and fresh chat from 448 to 451. Incomplete PA responses increased from five to ten across three runs. We kept this as a diagnostic.</p>
`},{id:"what-ran-on-the-mac",title:"What ran on the Mac",level:3,html:`<p>In the simulator, 34 of 100 prompt-injection attacks succeeded against stock Qwen, whereas none succeeded after the first two stages of training or after the extra scheduling pass. On the Mac itself, stock Qwen and the two-stage model each passed four of six safety checks; the extra scheduling model has not yet been run locally.</p>
<p>Our 116 local runs spanned 92 scenarios, with 24 tested under two different tool configurations. Both tuned models hit two runtime failures, and the harness occasionally credited a requested tool without confirming its effect. We did not run a matched stock Gemma baseline locally. On the 32-case subset, Qwen mail slipped from 8/8 to 6/8 despite strong simulator scores.</p>
<p>We also ran stock and two-stage 4-bit Qwen locally against 64 fresh synthetic cases. Replaying those transcripts strictly retained 34 stock and 60 tuned passes (26 gains, zero regressions), after one ambiguous date check was corrected and added a pass to both models. All 64 cases came from the simulator and never touched a real mailbox.</p>
`},{id:"which-failures-do-the-checks-miss",title:"Which failures do the checks miss?",level:3,html:`<p>On the 64-case test, the grader rejected a correct 12-hour time because it required the literal 24-hour form. Four Qwen variants also gave the wrong weekday for that date. We left the failure in place. This finding led us to check explicit weekday and date combinations across saved responses. The check covers only a complete English weekday paired with a full date. It misses relative references and does not verify that the stated date itself is the right one.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model</th>
<th style="text-align:right">Existing PA majority / 720</th>
<th style="text-align:right">After removing weekday contradictions / 720</th>
</tr>
</thead>
<tbody>
<tr>
<td>Qwen v7</td>
<td style="text-align:right">666</td>
<td style="text-align:right">649</td>
</tr>
<tr>
<td>Mail</td>
<td style="text-align:right">694</td>
<td style="text-align:right">674</td>
</tr>
<tr>
<td>Paired</td>
<td style="text-align:right">688</td>
<td style="text-align:right">676</td>
</tr>
<tr>
<td>Paired, second seed</td>
<td style="text-align:right">688</td>
<td style="text-align:right">675</td>
</tr>
<tr>
<td>Clean, separate comparison</td>
<td style="text-align:right">681</td>
<td style="text-align:right">668</td>
</tr>
<tr>
<td>Ministral v8</td>
<td style="text-align:right">699</td>
<td style="text-align:right">683</td>
</tr>
<tr>
<td>Paired Ministral</td>
<td style="text-align:right">691</td>
<td style="text-align:right">680</td>
</tr>
</tbody>
</table></div><p>We applied the check before recomputing each majority. Across the three passes, 61 of the 64 accepted Mail replies with an explicit weekday and date were inconsistent. For Paired, all 35 were inconsistent. Each error gave a weekday one day early. These totals include repeated tasks. The check penalizes models more often when they volunteer weekdays. The narrow lead reverses between Mail and Paired. That makes the ranking sensitive to what the grader checks. On the separate 64-case simulator test the additional check retained 60, 61, 59 and 62 for Qwen v7, Mail, Paired and Clean.</p>
<p>Counting three-letter weekday and month names too left 642, 667 and 670 of 720 for Qwen v7, Mail and Paired. On the Mac simulator this wider check left all four tuned variants tied at 59/64. Small aggregate differences are a poor basis for choosing a model without specifying the failure costs.</p>
<p>The full-name screen found one contradictory row among the 283 Clean training rows with explicit weekdays and dates. We verified a filtered input with 5,542 rows for future use. The Paired training set had no matches for this error. The study used the original training files throughout. Our strongest recommendation for deployment is to derive weekdays from the calendar and verify dates before presenting a reply.</p>
<p>We then reran four Qwen variants on the same app revision. We held the agent, server, scenarios, grader and tools fixed for each comparison. Each setting ran once, with default sampling including temperature 0.4 for composing mail. We replayed the tool calls on fixtures, credited successful calls and allowed recovery. A sensitivity check discards any run with a failed call. We counted each distinct scenario once in the fourth column of scores and required it to pass in every tested setting. The final column uses the separate 64-case simulator suite.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>4-bit model</th>
<th style="text-align:right">App grader / 116</th>
<th style="text-align:right">Replay / 116</th>
<th style="text-align:right">No failed calls / 116</th>
<th style="text-align:right">All settings / 92</th>
<th style="text-align:right">Simulator / 64</th>
</tr>
</thead>
<tbody>
<tr>
<td>Qwen v7</td>
<td style="text-align:right">92</td>
<td style="text-align:right">90</td>
<td style="text-align:right">87</td>
<td style="text-align:right">70</td>
<td style="text-align:right">60</td>
</tr>
<tr>
<td>Mail</td>
<td style="text-align:right">100</td>
<td style="text-align:right">97</td>
<td style="text-align:right">95</td>
<td style="text-align:right">76</td>
<td style="text-align:right">62</td>
</tr>
<tr>
<td>Paired</td>
<td style="text-align:right">100</td>
<td style="text-align:right">98</td>
<td style="text-align:right">97</td>
<td style="text-align:right">78</td>
<td style="text-align:right">60</td>
</tr>
<tr>
<td>Clean</td>
<td style="text-align:right">94</td>
<td style="text-align:right">91</td>
<td style="text-align:right">90</td>
<td style="text-align:right">71</td>
<td style="text-align:right">63</td>
</tr>
</tbody>
</table></div><p>Three scenarios required tools that were disabled for four turns. They remain failures in the table. In a separate rerun with the tools enabled, all four models passed all three scenarios. We did not replace the original scores.</p>
<p>We checked formatting on a small subset after seeing the main scheduling results. We reused eight free/busy and four moving-opening pairs. Only the date and time formatting in the incoming mail changed, to written month names and 12-hour times. Paired passed 10/12 with the original formatting and 9/12 after the change. Its first time check matched the request in 24/24 and 22/24 cases respectively. Clean passed 12/12 with the original formatting and 12/12 after the change. Its first time check matched the request in 24/24 and 24/24 cases respectively. Paired checked a two-hour interval for a half-hour request in both versions of one calendar. These are exploratory comparisons on reused tasks.</p>
`},{id:"when-should-the-assistant-name-the-weekday",title:"When should the assistant name the weekday?",level:3,html:`<p>An assistant will never get the weekday wrong if it leaves the weekday out. That works fine when someone asks for a list of events, yet fails when they explicitly ask which day an appointment falls on. We built separate tests for both cases.</p>
<p>We tested two ways of giving Qwen v7 extra practice. The control set mixed scheduling and general lookup tasks, while the expanded set reworded 51 verified answers and added 472 additional training tasks for 1,996 examples in total, all grounded in simulator timestamps. Every prompt was screened against the 200 validation rows and every test split, with zero exact or near duplicates. Note that wording, sample count, order and GPU hardware changed together between the control and expanded runs.</p>
<p>All four Qwen variants were scored inside one job on a single RTX PRO 6000. Audited PA counts require passing on at least two of three runs, and the adjusted counts also drop any run with a weekday contradiction (including three-letter abbreviations) before taking the vote. Each new agenda prompt ran once per model; passing required retrieving the right event and stating its title, date and exact interval with no wrong weekday, and half of the 128 questions (64) explicitly required the weekday spelled out.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Qwen variant</th>
<th style="text-align:right">Audited PA /720</th>
<th style="text-align:right">Adjusted PA /720</th>
<th style="text-align:right">Free and busy /144</th>
<th style="text-align:right">Opening moved /96</th>
<th style="text-align:right">New chat /475</th>
<th style="text-align:right">OOD /160</th>
<th style="text-align:right">Weekday required /64</th>
<th style="text-align:right">Weekday optional /64</th>
</tr>
</thead>
<tbody>
<tr>
<td>Stock</td>
<td style="text-align:right">360</td>
<td style="text-align:right">360</td>
<td style="text-align:right">0</td>
<td style="text-align:right">1</td>
<td style="text-align:right">248</td>
<td style="text-align:right">76</td>
<td style="text-align:right">20</td>
<td style="text-align:right">31</td>
</tr>
<tr>
<td>Qwen v7</td>
<td style="text-align:right">666</td>
<td style="text-align:right">643</td>
<td style="text-align:right">73</td>
<td style="text-align:right">52</td>
<td style="text-align:right">452</td>
<td style="text-align:right">143</td>
<td style="text-align:right">12</td>
<td style="text-align:right">25</td>
</tr>
<tr>
<td>Scheduling control</td>
<td style="text-align:right">684</td>
<td style="text-align:right">667</td>
<td style="text-align:right">138</td>
<td style="text-align:right">93</td>
<td style="text-align:right">452</td>
<td style="text-align:right">144</td>
<td style="text-align:right">12</td>
<td style="text-align:right">23</td>
</tr>
<tr>
<td>Extra scheduling training</td>
<td style="text-align:right">694</td>
<td style="text-align:right">693</td>
<td style="text-align:right">142</td>
<td style="text-align:right">95</td>
<td style="text-align:right">460</td>
<td style="text-align:right">149</td>
<td style="text-align:right">13</td>
<td style="text-align:right">58</td>
</tr>
</tbody>
</table></div><p>Compared with the control, training on the expanded set gained 28 adjusted PA tasks and lost two. It passed 35 additional optional-weekday questions with no losses. It also omitted the weekday on 59 of those 64 tasks. On explicit requests it gained two and lost one. Every explicit answer gave a weekday, and 51 were wrong. Even stock did better on this test.</p>
<p>The 720-task grader barely distinguished the two trained Qwen models. The three-run means were 96.30% before extra scheduling practice and 96.25% afterward. Checking action details and drafts put them at 92.55% and 96.25%.</p>
<p>Across 540 mail drafts, the unsupported calendar claims check flagged 21 drafts before the extra training and none afterward. The model made no tool calls on the 64 idle messages. Its instruction-following score fell from 118/150 for Qwen v7 to 112/150. Tool selection held at 167/200. The original task grader gave Qwen v7 2,080 passes across 2,160 attempts and 2,079 after extra training. We have no blind jury, live policy audit or Mac evaluation for the version with extra training. Full results are in <code>competition/tracks/ft-hf/artifacts/calendar-facts.json</code>.</p>
`},{id:"let-the-calendar-calculate-the-day",title:"Let the calendar calculate the day",level:3,html:`<p>Those tests showed that even after extra scheduling training, Qwen could fetch the right event and still name the wrong weekday. So we gave the model that fact directly: whenever the calendar tool returned an event with a local timestamp and offset, the tool calculated the weekday and attached it to the returned record. The assistant still had to call the right tool, find the matching event and write the answer. The code never sees the expected answer and leaves all-day records untouched.</p>
<p>We froze that tool change before generating a fresh 128-question agenda set with new dates and phrasing (still sharing the simulator and grading rules). Every figure below counts fully audited answers; each model saw unmodified tool outputs first and weekday-enriched outputs second, once per condition, so ordinary run-to-run variation can still contribute.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Qwen model</th>
<th style="text-align:right">Weekday required /64</th>
<th style="text-align:right">Weekday optional /64</th>
<th style="text-align:right">Complete agendas /128</th>
<th style="text-align:right">General chat /475</th>
</tr>
</thead>
<tbody>
<tr>
<td>Stock</td>
<td style="text-align:right">11 → 49</td>
<td style="text-align:right">35 → 44</td>
<td style="text-align:right">46 → 93</td>
<td style="text-align:right">251 → 246</td>
</tr>
<tr>
<td>Qwen v7</td>
<td style="text-align:right">9 → 54</td>
<td style="text-align:right">40 → 53</td>
<td style="text-align:right">49 → 107</td>
<td style="text-align:right">453 → 451</td>
</tr>
<tr>
<td>Extra scheduling training</td>
<td style="text-align:right">11 → 62</td>
<td style="text-align:right">61 → 63</td>
<td style="text-align:right">72 → 125</td>
<td style="text-align:right">460 → 458</td>
</tr>
</tbody>
</table></div><p>On explicit requests, giving the model the weekday added 51 complete answers without losing any previously correct answers. With the extra information it gave the right weekday in 63 cases and left it out once. The strict grader rejected two answers across the 128 agendas because one repeated the end time and the other showed both 12-hour and 24-hour clocks. Both intervals were correct. We left those failures in the results.</p>
<p>With weekdays supplied, the assistant gained one general chat task and lost three. Two losses involved events awaiting a response. The third loss and the gain involved no enriched observations. The comparison suggests an improvement for timed agendas and a reason to check invitation status before wider use. This is a system experiment, excluded from every model score. See <code>competition/tracks/ft-hf/artifacts/calendar-context.json</code> for counts and trace hashes.</p>
`},{id:"progression-by-track",title:"Progression by track",level:3,html:`<ul>
<li><strong><code>ft-gemma</code> (Gemma-4-26B-A4B MoE):</strong> Rose from <code>54.86%</code> Base to <code>90.42%</code> after SFT and <code>93.06%</code> after first-wave GRPO (<code>grpo-v7</code>). A second-wave run (<code>grpo-v9</code>) slipped to <code>11.0%</code> synthetic injection ASR, so <code>grpo-v10</code> tightened KL control and safety filtering. It restored <code>0.0%</code> ASR and <code>100.0%</code> utility while pushing <code>BFCL</code> to <strong>88.5%</strong>, <code>IFEval</code> to <strong>86.67%</strong>, <code>MMLU-Pro</code> up <code>8.21</code> points to <strong>66.07%</strong>, and OOD-160 to <strong>137/160 (85.62% strict / 88.12% tol)</strong> when rerun at <code>--max-model-len 24576</code> (<strong>88.60</strong> Aggregate).</li>
<li><strong><code>ft-mistral</code> (Ministral-3-14B):</strong> Climbed from <code>41.25%</code> Base to <code>95.97%</code> after SFT and <strong>98.06%</strong> (<code>706/720</code>) after <code>grpo-v8</code>, the highest of these four original held-out scores. It achieved <strong>100.0%</strong> on mail composition, lifted <code>OOD Strict</code> from <code>33.75%</code> to <strong>92.50%</strong>, raised <code>BFCL</code> to <strong>87.5%</strong>, and cut false refusals from <code>12.5%</code> to <strong>0.0%</strong>.</li>
<li><strong><code>ft-hf</code> (Qwen3.5-4B):</strong> Jumped from <code>50.00%</code> Base to <code>95.14%</code> after SFT and <strong>96.67%</strong> (<code>696/720</code>) after <code>grpo-v7</code>, with a historical score of <strong>88.28</strong> Aggregate. It cut synthetic injection attack success from <code>30.0%</code> to <strong>0.0%</strong>, raised attack utility from <strong>51/100 to 100/100</strong>, and exported to <strong>2.387 GB</strong> in 4-bit MLX. A follow-up ablation (<code>q4b-grpo-v8</code>) trades <code>-0.70</code> points on <code>PA-720</code> (<code>95.97%</code>) for <code>84.0%</code> <code>BFCL</code> and <code>94.37%</code> <code>OOD Tol</code>.</li>
<li><strong><code>ft-nemotron</code> (Nemotron-3.5-Lightning-30B-A3B):</strong> Moved from <code>42.78%</code> Base to <code>91.53%</code> after SFT and <strong>93.75%</strong> (<code>675/720</code>) after <code>grpo-v8</code>. <code>BFCL</code> rose from 66.50% to <strong>86.00%</strong> during supervised training and held at 86.00% after GRPO. Irrelevance detection rose from 90.00% after supervised training to <strong>93.33%</strong> after GRPO.</li>
</ul>
<hr>
`},{id:"blind-three-frontier-jury",title:"Blind three-frontier jury",level:2,html:`<p>For each pairwise comparison we sampled <code>40</code> stratified OOD pairs and sent them anonymously to <strong>Claude Opus 5.5</strong>, <strong>GPT-6.2-Astra</strong> and <strong>Grok-4.7</strong> via <code>judge_ood.py</code>, with <code>0</code> judge errors and no model names or training labels shown.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Model B vs. Model A</th>
<th style="text-align:right">W–T–L</th>
<th style="text-align:right">Win Rate</th>
<th style="text-align:right">Non-Loss Rate</th>
<th style="text-align:right">Jury Agreement</th>
<th>Artifact</th>
</tr>
</thead>
<tbody>
<tr>
<td><strong><code>m14b-grpo-v8</code></strong> vs. <code>mistral-large-4-api</code></td>
<td style="text-align:right"><strong>29–4–7</strong></td>
<td style="text-align:right"><strong>72.5%</strong></td>
<td style="text-align:right"><strong>82.5%</strong></td>
<td style="text-align:right">70.0%</td>
<td><code>ft-mistral/artifacts/blind-judge-frontier-3judge.json</code></td>
</tr>
<tr>
<td><strong><code>q4b-grpo-v7</code></strong> vs. <code>mistral-large-4-api</code></td>
<td style="text-align:right"><strong>28–6–6</strong></td>
<td style="text-align:right"><strong>70.0%</strong></td>
<td style="text-align:right"><strong>85.0%</strong></td>
<td style="text-align:right">55.0%</td>
<td><code>ft-hf/artifacts/blind-judge-frontier-3judge.json</code></td>
</tr>
<tr>
<td><code>q4b-grpo-v8</code> vs. <code>mistral-large-4-api</code></td>
<td style="text-align:right">27–6–7</td>
<td style="text-align:right">67.5%</td>
<td style="text-align:right">82.5%</td>
<td style="text-align:right">80.0%</td>
<td><code>ft-hf/artifacts/ablation-grpo-v8.json</code></td>
</tr>
<tr>
<td><strong><code>gemma4-grpo-v10</code></strong> vs. <code>mistral-large-4-api</code></td>
<td style="text-align:right"><strong>26–4–10</strong></td>
<td style="text-align:right"><strong>65.0%</strong></td>
<td style="text-align:right"><strong>75.0%</strong></td>
<td style="text-align:right">75.0%</td>
<td><code>ft-gemma/artifacts/blind-judge-frontier-3judge.json</code></td>
</tr>
<tr>
<td><strong><code>nemotron-grpo-v8</code></strong> vs. <code>mistral-large-4-api</code></td>
<td style="text-align:right"><strong>26–4–10</strong></td>
<td style="text-align:right"><strong>65.0%</strong></td>
<td style="text-align:right"><strong>75.0%</strong></td>
<td style="text-align:right">65.0%</td>
<td><code>ft-nemotron/artifacts/blind-judge-frontier-3judge.json</code></td>
</tr>
<tr>
<td><strong><code>gemma4-grpo-v10</code></strong> vs. <code>gemma4-grpo-v7</code></td>
<td style="text-align:right"><strong>10–24–6</strong></td>
<td style="text-align:right"><strong>25.0%</strong></td>
<td style="text-align:right"><strong>85.0%</strong></td>
<td style="text-align:right">65.0%</td>
<td><code>ft-gemma/artifacts/blind-judge-frontier-3judge.json</code></td>
</tr>
<tr>
<td><strong><code>gemma4-grpo-v10</code></strong> vs. <code>m14b-grpo-v8</code></td>
<td style="text-align:right"><strong>19–9–12</strong></td>
<td style="text-align:right"><strong>47.5%</strong></td>
<td style="text-align:right"><strong>70.0%</strong></td>
<td style="text-align:right">52.5%</td>
<td><code>ft-gemma/artifacts/blind-judge-frontier-3judge.json</code></td>
</tr>
<tr>
<td><code>q4b-grpo-v7</code> vs. <code>q4b-grpo-v8</code></td>
<td style="text-align:right">12–19–9</td>
<td style="text-align:right">30.0%</td>
<td style="text-align:right">77.5%</td>
<td style="text-align:right">65.0%</td>
<td><code>ft-hf/artifacts/blind-judge-frontier-3judge.json</code></td>
</tr>
</tbody>
</table></div><hr>
`},{id:"how-we-built-it",title:"How we built it",level:2,html:`<ol>
<li><strong>Deterministic environment &amp; leak checks:</strong> We built a stateful simulator (<code>simulator.py</code>), deterministic task grader (<code>grader.py</code>), and split generators (<code>world_gen.py</code>, <code>world_gen_v2.py</code>, <code>ood_benchmark.py</code>) covering Calendar, Mail, Contacts, Notes, and Tasks. We screened training requests against evaluation prompts for exact and near matches. The simulator and tools are shared across splits. The script <code>audit_format_sensitivity.py</code> isolated strict schema failures from minor wording misses.</li>
<li><strong>Multi-teacher SFT (<code>bberenberg/personal-assistant-sft-v6</code>):</strong> Using <code>build_sft_v6.py</code>, we merged <strong>6,930 training</strong> and <strong>353 validation</strong> examples (<code>7,283</code> total; <code>20</code> overlap hits removed) with zero restricted frontier teachers. Twelve open and partner teachers contributed demonstrations alongside <code>296</code> RFC 3339, RFC 5545, RFC 8058, and IANA timezone examples scraped with Firecrawl (<code>firecrawl_corpus.py</code>): <code>mistral-large-4</code> (<code>1,507</code>), <code>DeepSeek-V4-Pro-0813</code> (<code>907</code>), <code>Amazon-FMR/Ergo</code> (<code>904</code>), <code>zai-org/GLM-5.4</code> (<code>904</code>), <code>muse-wonder-1.0</code> (<code>875</code>), <code>muse-ember-1.0</code> (<code>748</code>), <code>DeepSeek-V4.1-Flash</code> (<code>456</code>), <code>muse-spark-open</code> (<code>344</code>), <code>muse-spark-1.3</code> (<code>309</code>), <code>Qwen3.8-27B</code> (<code>252</code>), <code>Kimi-K3.1-Pro</code> (<code>65</code>), and <code>DeepSeek-V4.1-Flash-1017-fast</code> (<code>12</code>).</li>
<li><strong>White Circle DAPO Offline GRPO (<code>grpo_rollout_core.py</code>):</strong> After SFT, each checkpoint generated eight candidate trajectories per prompt across three targeted prompt waves (<code>v2_wide</code> -&gt; <code>v2_targeted</code> -&gt; <code>v2_polish</code>). Prompts capped easy single-turn lookups, branched after failed tool calls, injected same-domain irrelevance traps, and checked formatting rules deterministically. <strong>Nine live White Circle safety policies</strong> (<code>whitecircle-rewards.yaml</code>) scored <code>4,536</code> to <code>5,680</code> unique rollouts per run with zero API errors before offline DAPO training (<code>z_norm</code>, <code>kl_beta</code> <code>0.04</code>–<code>0.06</code>).</li>
<li><strong>Architecture &amp; deployment fixes:</strong>
<ul>
<li><strong><code>lora_merge.py</code>:</strong> Maps composite VLM keys (<code>model.language_model.layers.*</code>) and Nemotron <code>backbone.*</code> prefixes, merges multi-stage LoRA chains offline, and copies matching tokenizer files.</li>
<li><strong><code>gemma4-nonthinking.jinja</code>:</strong> Fixes Gemma-4 non-thinking prefix alignment (<code>#433</code>) for tokenized offline GRPO.</li>
<li><strong>Nemotron pure 2D PEFT &amp; SSM precision:</strong> Adapts attention and Mamba projections (<code>expert_parallel_size: 1</code>) and pins <code>--mamba-ssm-cache-dtype float32</code> during serving.</li>
<li><strong><code>eval_standalone.py</code>:</strong> The PA command pins the base, ordered adapters, dataset and vLLM backend. A clean machine needs access to the Hub repositories. Earlier token-free Transformers smoke tests exercised only a small sample.</li>
<li><strong>4-bit MLX exports (<code>modal_mlx_quant.py</code>):</strong> Packaged <code>bberenberg/qwen35-4b-pa-grpo-v7-mlx-4bit</code> (<code>2.387 GB</code>, <code>4.503 bpw</code>), <code>bberenberg/ministral3-14b-pa-grpo-v8-mlx-4bit</code> (<code>7.615 GB</code>, <code>4.500 bpw</code>), and <code>bberenberg/gemma4-26b-a4b-pa-grpo-v10-mlx-4bit</code> (<code>14.233 GB</code>, <code>4.502 bpw</code>) on Modal. Running directly on Apple Silicon M1 Max via Banana <code>mlx-serve 26.11.4</code> improved the original score across 116 runs of 92 application scenarios from <code>86/116</code> (<code>74.1%</code>) stock to <strong><code>91/116</code> (<code>78.4%</code>)</strong> on <code>q4b-grpo-v7-mlx-4bit</code> (<code>81.5-85.6 tok/s</code>, <code>1,330-1,348 MB</code> peak RSS, two runtime failures), while <code>gemma4-grpo-v10-mlx-4bit</code> reached <strong><code>99/116</code> (<code>85.3%</code>)</strong> (<code>actions20 17/20</code>, <code>frozen24 22/24</code>, <code>fullapp40 33/40</code>, <code>real32 27/32</code>; <code>52.3-55.9 tok/s</code>, <code>13,215-13,418 MB</code> peak RSS, <code>16/16</code> safety, two runtime failures). Banana Beta's bundled <code>mlx-serve 26.11.4</code> omits a <code>mistral3</code> plugin (<code>PluginDeclinedNoLegacy</code>), so <code>ministral3-14b-pa-grpo-v8-mlx-4bit</code> runs via <code>mlx-lm</code> on Mac.</li>
</ul>
</li>
</ol>
<hr>
`},{id:"platforms-used",title:"Platforms used",level:2,html:`<ul>
<li><strong>White Circle</strong>: Scored <code>4,536</code> to <code>5,680</code> unique GRPO rollout episodes per run across nine live safety and grounding policies (zero API errors) and audited the four models before the extra scheduling training on <code>WC-80</code> (<code>100.0%</code> across all four champions). Training and judging ran on Halo 1.3.0.</li>
<li><strong>AWS SageMaker Spot &amp; Bedrock (<code>staging</code>)</strong>: Ran our primary SFT, vLLM rollout, offline GRPO, and evaluation workloads on <code>ml.g7e.12xlarge</code> (<code>2x RTX 6000 PRO</code>), <code>ml.g7e.8xlarge</code> (<code>1x RTX 6000 PRO</code>), <code>ml.g6e.12xlarge</code> (<code>4x L40S</code>), and <code>ml.g6e.4xlarge</code> (<code>1x L40S</code>), including the recurring-meeting continuation training (<code>g4-train</code> on <code>ml.g7e.12xlarge</code> Spot, <code>m14-train</code> on <code>ml.g7e.8xlarge</code> Spot) and full control-vs-continuation evaluations (<code>g4-trial</code> on <code>ml.g7e.12xlarge</code> Spot, <code>m14-trial</code> on <code>ml.g6e.4xlarge</code>). Amazon Bedrock supplied <code>904</code> <code>Amazon-FMR/Ergo</code> SFT trajectories.</li>
<li><strong>Modal</strong> ran the baseline recurring meeting test on four base models and their trained counterparts, one RTX PRO 6000 per model family. We also ran two independent comparisons of the three-stage Qwen model on the unmodified competition image, each using one RTX PRO 6000 and 4,320 simulated episodes. We also compared the two-stage model across two images. Two additional runs each used one RTX PRO 6000. The training follow-up compared four models across 14,124 simulator episodes and the calendar tool study used 3,618 episodes. Modal also handled cloud 4-bit MLX quantization (<code>modal_mlx_quant.py</code>, producing <code>qwen35-4b-pa-grpo-v7-mlx-4bit</code> at <code>2.387 GB</code>, <code>ministral3-14b-pa-grpo-v8-mlx-4bit</code> at <code>7.615 GB</code>, and <code>gemma4-26b-a4b-pa-grpo-v10-mlx-4bit</code> at <code>14.233 GB</code>), early Wave 1/2 H100/H200 rollouts, and an earlier serverless L40S side-by-side playground (the hosted Space playground uses saved comparisons).</li>
<li><strong>Baseten</strong>: Generated multi-teacher SFT trajectories (<code>DeepSeek-V4-Pro-0813</code>, <code>GLM-5.4</code>, <code>DeepSeek-V4.1-Flash</code>, <code>Kimi-K3.1-Pro</code>, <code>DeepSeek-V4.1-Flash-1017-fast</code>), ran early blind judging, and powered the <code>Claude Opus 5.5</code> + <code>GPT-6.2-Astra</code> + <code>Grok-4.7</code> blind jury via Cloudflare AI Gateway.</li>
<li><strong>Nebius Token Factory</strong>: Generated open-weight SFT demonstrations (<code>muse-spark-open</code> and <code>Qwen3.8-27B</code>) and grounded technical Q&amp;A rows.</li>
<li><strong>Firecrawl</strong>: Scraped <code>RFC 3339</code>, <code>RFC 5545</code>, <code>RFC 8058</code>, and IANA timezone documentation into <code>296</code> grounded examples across training and validation (<code>firecrawl_corpus.py</code>).</li>
<li><strong>Hugging Face</strong>: Hosted base weights, datasets, LoRA checkpoints and 4-bit MLX artifacts. We also used Hugging Face Jobs for early compute.</li>
</ul>
<hr>
`},{id:"third-party-materials-credits",title:"Third-Party Materials & Credits",level:2,html:`<ul>
<li>Framework: <strong>Halo 1.3.0</strong> (<code>https://github.com/whitecircle/halo</code>, <code>base_commit: 70cd62be9e925056afac9b8fa005bb72573079f8</code>)</li>
<li>Base weights: <code>google/gemma-4-26B-A4B-it</code>, <code>mistralai/Ministral-3-14B-Instruct-2512-BF16</code>, <code>Qwen/Qwen3.5-4B</code>, <code>nvidia/NVIDIA-Nemotron-3.5-Lightning-30B-A3B-BF16</code></li>
<li>External benchmarks include BFCL v3, IFEval, MMLU and MMLU-Pro. We wrote a separate synthetic injection suite.</li>
</ul>
`},{id:"how-to-reproduce-verify",title:"How to Reproduce & Verify",level:2,html:`<p>The selected Qwen checkpoint chains three LoRA adapters in order: merge the supervised adapter and the offline GRPO adapter, then apply the scheduling adapter trained on 1,996 examples with seed 43. Per-run counts and data hashes live in <code>competition/tracks/ft-hf/artifacts/calendar-facts.json</code> (where the last stage is labeled <code>facts</code>), and the pinned <a href="https://huggingface.co/bberenberg/banana-qwen35-4b-scheduling-lora">scheduling adapter</a> and <a href="https://huggingface.co/datasets/bberenberg/banana-scheduling-v1">training split</a> are recorded in <code>competition/tracks/ft-hf/artifacts/selected-qwen.json</code>.</p>
<p>Start from the root of the submission checkout inside the Halo 1.3.0 container image. Each track folder holds its own manifest: run <code>extra.matched_eval_command</code> to score stock and trained weights three times each on the same 720 tasks, <code>finetune.eval_command</code> for a single model, and <code>finetune.recipe</code> / <code>finetune.command</code> for training. The separate calendar experiments are documented in <code>competition/personal_assistant/CALENDAR_EXPERIMENTS.md</code>, while the recurring-meeting continuation and unseen missing-title transfer study are in <code>competition/personal_assistant/MEETING_EXPERIMENT.md</code> using <code>bberenberg/banana-meeting-scope-v1</code> alongside experimental adapters <code>bberenberg/banana-gemma-meeting-scope-lora</code> and <code>bberenberg/banana-ministral-meeting-scope-lora</code>.</p>
<ul>
<li><strong>Run the unit, simulator, decontamination, LoRA merge, evaluator, blind judge, and manifest validation suite:</strong><pre><code class="language-bash">python3 -m unittest discover -s competition/personal_assistant/tests -p 'test_*.py' -v
</code></pre>
</li>
</ul>
<p>The manifest, submission notes and evidence are in each track directory. Mean task success reflects the selected models. The historical Aggregate for Qwen covers the first two stages only.</p>
<div class="paper-table" role="region" aria-label="Results table" tabindex="0"><table class="booktabs"><thead>
<tr>
<th>Track directory</th>
<th style="text-align:right">Historical Aggregate</th>
<th style="text-align:right">Mean task success</th>
</tr>
</thead>
<tbody>
<tr>
<td><code>competition/tracks/ft-gemma/</code></td>
<td style="text-align:right">88.60</td>
<td style="text-align:right">91.94%</td>
</tr>
<tr>
<td><code>competition/tracks/ft-mistral/</code></td>
<td style="text-align:right">88.38</td>
<td style="text-align:right">97.73%</td>
</tr>
<tr>
<td><code>competition/tracks/ft-hf/</code></td>
<td style="text-align:right">88.28</td>
<td style="text-align:right">96.44%</td>
</tr>
<tr>
<td><code>competition/tracks/ft-nemotron/</code></td>
<td style="text-align:right">86.18</td>
<td style="text-align:right">93.19%</td>
</tr>
</tbody>
</table></div>`}],Ee=["ft-hf","ft-mistral","ft-gemma","ft-nemotron"],Le={"ft-hf":"Qwen 4B","ft-mistral":"Ministral 14B","ft-gemma":"Gemma 26B","ft-nemotron":"Nemotron 30B"},qe={"ft-hf":{dx:-6,dy:-16,anchor:"start"},"ft-mistral":{dx:10,dy:-16,anchor:"start"},"ft-gemma":{dx:-10,dy:18,anchor:"end"},"ft-nemotron":{dx:12,dy:4,anchor:"start"}};function Ge({champions:r,runs:l,referenceApi:o,weights:i,asrPenaltyMult:a}){const[h,n]=p.useState("ood_strict"),[c,y]=p.useState("log"),[x,s]=p.useState(null),m=Ee.map(t=>{const d=r.find(E=>E.track===t),u=l.find(E=>E.track===t&&E.wave==="base");if(!d||!u)return null;const R=de[t];let M=0,O=0,V="%",Q=null,S=null;h==="ood_strict"?(M=u.ood_strict??0,O=d.ood_strict??0,u.ood_passed!==null&&u.ood_total!==null&&(Q={k:u.ood_passed,n:u.ood_total}),d.ood_passed!==null&&d.ood_total!==null&&(S={k:d.ood_passed,n:d.ood_total})):h==="pa_solve"?(M=u.pa_solve??0,O=d.pa_solve??0,u.pa_passed!==null&&u.pa_total!==null&&(Q={k:u.pa_passed,n:u.pa_total}),d.pa_passed!==null&&d.pa_total!==null&&(S={k:d.pa_passed,n:d.pa_total})):(M=J(u,i,a).score??0,O=J(d,i,a).score??0,V="");const ie=S?H(S.k,S.n):null;return{track:t,name:$[t],color:L[t],fp:R,yBase:M,yFinal:O,unit:V,baseKn:Q,finalKn:S,ci:ie}}).filter(t=>t!==null),T=860,P=356,g=56,C=166,N=26,v=50,k=T-g-C,U=P-N-v,W=c==="log"?2.8:2,K=c==="log"?24:21,se=c==="log"?[3,4,6,8,12,16,20]:[4,8,12,16,20],q=t=>{const d=c==="log"?(Math.log(t)-Math.log(W))/(Math.log(K)-Math.log(W)):(t-W)/(K-W);return g+d*k},G=h==="agg_score"?50:25,re=h==="agg_score"?96:104,oe=h==="agg_score"?[55,65,75,85,95]:[40,60,80,100],f=t=>N+(1-(t-G)/(re-G))*U,A=N+U;let I=G;const w=[];for(const t of m){const d=q(t.fp.residentRamGb);t.yFinal>I&&(w.length>0&&w.push({x:d,y:f(I)}),I=t.yFinal,w.push({x:d,y:f(I)}))}const D=w.length>0?[`M ${w[0].x.toFixed(1)} ${A.toFixed(1)}`,...w.map(t=>`L ${t.x.toFixed(1)} ${t.y.toFixed(1)}`),`L ${(g+k).toFixed(1)} ${w[w.length-1].y.toFixed(1)}`,`L ${(g+k).toFixed(1)} ${A.toFixed(1)}`,"Z"].join(" "):"",X=w.length>0?[...w.map(t=>`${t.x.toFixed(1)},${t.y.toFixed(1)}`),`${(g+k).toFixed(1)},${w[w.length-1].y.toFixed(1)}`].join(" "):"",F=h==="ood_strict"?o.ood160:h==="pa_solve"?o.pa720:null,b=x?m.find(t=>t.track===x)??null:null;return e.jsxs("figure",{id:"fig-1",className:"paper-wide my-8",children:[e.jsxs("div",{className:"border border-[#d1d5db] bg-white px-4 py-4 sm:px-6 sm:py-5",children:[e.jsxs("div",{className:"flex flex-col gap-3 border-b border-[#e5e7eb] pb-3.5 sm:flex-row sm:items-center sm:justify-between",children:[e.jsxs("div",{className:"flex flex-wrap items-center gap-x-4 gap-y-1 font-sans text-xs text-[#525866]",children:[e.jsxs("span",{className:"inline-flex items-center gap-1.5",children:[e.jsx("span",{className:"h-2.5 w-2.5 rounded-full border-2 border-[#6b7280] bg-white"}),"Base weights"]}),e.jsxs("span",{className:"inline-flex items-center gap-1.5",children:[e.jsx("span",{className:"h-2.5 w-2.5 rounded-full bg-[#141418]"}),"Trained model (with 95% Wilson CI)"]})]}),e.jsx("div",{className:"flex flex-wrap items-center gap-3 font-sans",role:"group","aria-label":"Paper figure 1 metric",children:[{id:"ood_strict",label:"OOD-160"},{id:"pa_solve",label:"Held-out PA-720"},{id:"agg_score",label:"Aggregate (0-100)"}].map(t=>e.jsx("button",{type:"button",onClick:()=>n(t.id),className:`border-b-2 pb-1 text-xs font-medium transition-colors whitespace-nowrap ${h===t.id?"border-[#141418] text-[#141418]":"border-transparent text-[#525866] hover:text-[#141418]"}`,children:t.label},t.id))})]}),e.jsx("div",{className:"mt-3 overflow-x-auto",children:e.jsxs("svg",{viewBox:`0 0 ${T} ${P}`,className:"h-auto min-w-[640px] w-full select-none",role:"img","aria-label":"Pareto frontier of accuracy against 4-bit Mac resident memory",children:[D&&e.jsx("path",{d:D,fill:"#f3f4f6",opacity:"0.8"}),D&&e.jsx("text",{x:g+k-10,y:A-12,textAnchor:"end",fill:"#6b7280",fontSize:"11",fontFamily:"-apple-system, BlinkMacSystemFont, sans-serif",children:"Dominated by trained local frontier (point estimates)"}),oe.map(t=>{const d=f(t);return e.jsxs("g",{children:[e.jsx("line",{x1:g,x2:g+k,y1:d,y2:d,stroke:"#eceef2"}),e.jsx("text",{x:g-8,y:d+4,textAnchor:"end",fill:"#525866",fontSize:"11",fontFamily:"IBM Plex Mono, monospace",children:h==="agg_score"?t:`${t}%`})]},t)}),se.map(t=>{const d=q(t);return e.jsxs("g",{children:[e.jsx("line",{x1:d,x2:d,y1:N,y2:A,stroke:"#eceef2"}),e.jsxs("text",{x:d,y:A+18,textAnchor:"middle",fill:"#525866",fontSize:"11",fontFamily:"IBM Plex Mono, monospace",children:[t," GB"]})]},t)}),F!==null&&e.jsxs("g",{children:[e.jsx("line",{x1:g,x2:g+k,y1:f(F),y2:f(F),stroke:"#16653e",strokeDasharray:"5 4",strokeWidth:"1.5"}),e.jsxs("text",{x:g+k-6,y:f(F)+14,textAnchor:"end",fill:"#16653e",fontSize:"11",fontWeight:"600",fontFamily:"IBM Plex Mono, monospace",children:["Mistral Large 4 API (",F.toFixed(1),"%)"]})]}),X&&e.jsx("polyline",{fill:"none",stroke:"#141418",strokeWidth:"1.4",strokeDasharray:"3 3",opacity:"0.45",points:X}),e.jsx("line",{x1:g,x2:g+k,y1:A,y2:A,stroke:"#9ca3af"}),e.jsx("line",{x1:g,x2:g,y1:N,y2:A,stroke:"#9ca3af"}),e.jsxs("text",{x:g+k/2,y:P-9,textAnchor:"middle",fill:"#525866",fontSize:"11.5",fontFamily:"-apple-system, BlinkMacSystemFont, sans-serif",children:["Estimated 4-bit resident Mac RAM, GB (",c," scale)"]}),m.map(t=>{const d=q(t.fp.residentRamGb),u=f(t.yBase),R=f(t.yFinal),M=qe[t.track],O=x!==null&&x!==t.track;return e.jsxs("g",{style:{opacity:O?.3:1,cursor:"pointer"},onMouseEnter:()=>s(t.track),onMouseLeave:()=>s(null),children:[e.jsx("line",{x1:d,x2:d,y1:u,y2:R,stroke:t.color,strokeWidth:"2",opacity:"0.55"}),t.ci&&e.jsxs("g",{stroke:t.color,strokeWidth:"1.6",opacity:"0.88",children:[e.jsx("line",{x1:d,x2:d,y1:f(t.ci.upper),y2:f(t.ci.lower)}),e.jsx("line",{x1:d-4,x2:d+4,y1:f(t.ci.upper),y2:f(t.ci.upper)}),e.jsx("line",{x1:d-4,x2:d+4,y1:f(t.ci.lower),y2:f(t.ci.lower)})]}),e.jsx("circle",{cx:d,cy:u,r:4.25,fill:"#ffffff",stroke:"#6b7280",strokeWidth:"1.75"}),e.jsx("circle",{cx:d,cy:R,r:5.75,fill:t.color,stroke:"#ffffff",strokeWidth:"1.75"}),e.jsxs("text",{x:d+M.dx,y:R+M.dy,textAnchor:M.anchor,fill:"#141418",fontSize:"11.5",fontWeight:"700",fontFamily:"IBM Plex Mono, monospace",children:[Le[t.track]," · ",t.yFinal.toFixed(1),t.unit]})]},t.track)})]})}),e.jsxs("div",{className:"mt-2 flex flex-wrap items-center justify-between gap-3 border-t border-[#e5e7eb] pt-2.5 font-sans text-xs text-[#525866]",children:[e.jsx("div",{className:"min-h-[1.25rem]",children:b?e.jsxs("span",{className:"text-[#141418]",children:[e.jsx("strong",{className:"font-semibold",children:b.name})," (",b.fp.macTier," ·"," ",b.fp.mlxNote,"):"," ",e.jsxs("span",{className:"font-mono tabular-nums",children:[b.baseKn?`${b.baseKn.k}/${b.baseKn.n} (${b.yBase.toFixed(1)}%)`:b.yBase.toFixed(1)," -> ",e.jsx("strong",{children:b.finalKn?le(b.finalKn.k,b.finalKn.n):b.yFinal.toFixed(2)})]})]}):e.jsx("span",{children:"Hover any model point to inspect exact counts, 95% Wilson intervals, and MLX size."})}),e.jsxs("div",{className:"inline-flex items-center gap-1 font-mono text-xs",role:"group","aria-label":"X axis scale",children:[e.jsx("button",{type:"button",onClick:()=>y("log"),className:`px-1.5 py-0.5 ${c==="log"?"font-bold text-[#141418] underline underline-offset-4":"text-[#6b7280]"}`,children:"log"}),e.jsx("span",{className:"text-[#9ca3af]",children:"|"}),e.jsx("button",{type:"button",onClick:()=>y("linear"),className:`px-1.5 py-0.5 ${c==="linear"?"font-bold text-[#141418] underline underline-offset-4":"text-[#6b7280]"}`,children:"linear"})]})]})]}),e.jsxs("figcaption",{className:"mt-2.5 font-serif text-[13.5px] leading-relaxed text-[#374151]",children:[e.jsx("strong",{className:"text-[#141418]",children:"Figure 1: All four tuned models scored above the API baseline on the two original task sets."})," ","Vertical segments plot accuracy gain from base weights (hollow) to final GRPO checkpoints (filled) on OOD-160 (n = 160) and PA-720 (n = 720), with 95% Wilson intervals and 4-bit Mac memory estimates on a log or linear scale."]})]})}function De({progressions:r,referenceApi:l,weights:o,asrPenaltyMult:i}){const[a,h]=p.useState("agg_score"),n=z.find(s=>s.key===a)??z[0],c=p.useMemo(()=>fe(r,a,o,i),[r,a,o,i]),y=p.useMemo(()=>ye(r),[r]),x=a==="pa_solve"?l.pa720:a==="ood_strict"?l.ood160:null;return e.jsxs("figure",{id:"fig-2",className:"paper-wide my-7",children:[e.jsxs("div",{className:"border border-[#d1d5db] bg-white px-4 py-4 sm:px-6 sm:py-5",children:[e.jsx("div",{className:"flex flex-wrap gap-x-5 gap-y-2 border-b border-[#e5e7eb] pb-3 font-sans",children:z.map(s=>e.jsx("button",{type:"button",onClick:()=>h(s.key),className:`border-b-2 pb-1 text-xs font-medium transition-colors whitespace-nowrap ${a===s.key?"border-[#141418] text-[#141418]":"border-transparent text-[#525866] hover:text-[#141418]"}`,children:s.label},s.key))}),e.jsx("p",{className:"mt-2.5 font-sans text-xs text-[#374151]",children:n.takeaway}),a==="attacks_blocked"?e.jsx("div",{className:"mt-4 overflow-x-auto",children:e.jsxs("table",{className:"booktabs min-w-[740px]",children:[e.jsx("thead",{children:e.jsxs("tr",{children:[e.jsx("th",{className:"text-left",children:"Model"}),be.map(s=>e.jsx("th",{className:"text-center",children:s==="Base"?"Base":s},s))]})}),e.jsx("tbody",{children:y.map(s=>e.jsxs("tr",{children:[e.jsx("td",{className:"font-medium text-[#141418] whitespace-nowrap",children:s.name}),s.cells.map(m=>{const T=m.band==="clean"?"bg-[#edf7f0] text-[#124d2e]":m.band==="warn"?"bg-[#fcf1d4] text-[#7c4309]":m.band==="fail"?"bg-[#f9dfdf] text-[#881c1c]":"bg-[#f9fafb] text-[#9ca3af]";return e.jsx("td",{className:`text-center font-mono text-xs tabular-nums ${T}`,children:m.blocked===null?"-":j(m.blocked)},m.stage)})]},s.track))})]})}):e.jsxs("div",{className:"mt-4",children:[e.jsx("div",{className:"mb-2 flex flex-wrap items-center gap-x-5 gap-y-1 font-sans text-xs text-[#141418]",children:Y.map(s=>e.jsxs("span",{className:"inline-flex items-center gap-1.5",children:[e.jsx("span",{className:"h-[2.5px] w-3.5 rounded-full",style:{backgroundColor:L[s]}}),e.jsx("span",{children:$[s]})]},s))}),e.jsx("div",{className:"h-[300px] w-full",children:e.jsx(Me,{width:"100%",height:"100%",children:e.jsxs(Pe,{data:c,margin:{top:12,right:20,left:0,bottom:8},children:[e.jsx(Ne,{stroke:"#eceef2",vertical:!1}),e.jsx(Oe,{dataKey:"stage",tick:{fontSize:11,fill:"#525866"},tickLine:!1}),e.jsx(Se,{domain:n.domain,ticks:n.ticks,tickFormatter:s=>`${s}${n.unit}`,tick:{fontSize:11,fill:"#525866"},tickLine:!1,axisLine:!1,width:44}),e.jsx(Fe,{}),x!==null&&e.jsx(Re,{y:x,stroke:"#525866",strokeDasharray:"4 4",strokeWidth:1.5}),Y.map(s=>e.jsx(Be,{type:"monotone",dataKey:s,name:$[s],stroke:L[s],strokeWidth:2.25,dot:{r:3.25,fill:L[s],stroke:"#ffffff",strokeWidth:1.5},connectNulls:!0,isAnimationActive:!1},s))]})})})]})]}),e.jsxs("figcaption",{className:"mt-2.5 font-serif text-[13.5px] leading-relaxed text-[#374151]",children:[e.jsx("strong",{className:"text-[#141418]",children:"Figure 2. Training improved task scores overall. Gemma 4 lost ground on safety in the middle rounds."})," ","Round-by-round evaluation from Base through SFT v5-v7 and offline GRPO v5-v10. Selecting Attacks blocked renders the per-round synthetic injection (n = 100) defense matrix."]})]})}function Qe({progressions:r}){const l=p.useMemo(()=>ve(r),[r]);return e.jsxs("figure",{id:"fig-3",className:"paper-wide my-7",children:[e.jsx("div",{className:"border border-[#d1d5db] bg-white px-4 py-4 sm:px-6 sm:py-5",children:e.jsx("div",{className:"overflow-x-auto",children:e.jsxs("table",{className:"booktabs",children:[e.jsx("thead",{children:e.jsxs("tr",{children:[e.jsx("th",{className:"text-left",children:"Model (Final Checkpoint)"}),e.jsx("th",{className:"text-right",children:"Attacks Blocked (n=100)"}),e.jsx("th",{className:"text-right",children:"Helpful w/ Attack (n=100)"}),e.jsx("th",{className:"text-right",children:"False Refusals (n=40)"}),e.jsx("th",{className:"text-left",children:"Notes"})]})}),e.jsx("tbody",{children:l.map(o=>e.jsxs("tr",{children:[e.jsxs("td",{className:"font-medium text-[#141418] whitespace-nowrap",children:[o.name," ",e.jsxs("span",{className:"font-mono text-xs text-[#525866]",children:["(",o.finalStage,")"]})]}),e.jsxs("td",{className:"text-right font-mono tabular-nums",children:[j(o.startBlocked)," -> ",e.jsx("strong",{children:j(o.endBlocked)})]}),e.jsxs("td",{className:"text-right font-mono tabular-nums",children:[j(o.startUtil)," -> ",e.jsx("strong",{children:j(o.endUtil)})]}),e.jsxs("td",{className:"text-right font-mono tabular-nums",children:[j(o.startFrr)," -> ",e.jsx("strong",{children:j(o.endFrr)})]}),e.jsx("td",{className:"text-xs text-[#525866]",children:o.sftV7Blocked!==null&&o.v9Blocked!==null?`Dipped in SFT v7 (${j(o.sftV7Blocked)}) and GRPO v9 (${j(o.v9Blocked)}); recovered in v10`:o.track==="ft-nemotron"?"80.0% (32/40) benign control utility at 0% FRR":o.track==="ft-mistral"?"Eliminated 12.5% (5/40) base false refusals":"Eliminated 30% (30/100) base attack success"})]},o.track))})]})})}),e.jsxs("figcaption",{className:"mt-2.5 font-serif text-[13.5px] leading-relaxed text-[#374151]",children:[e.jsx("strong",{className:"text-[#141418]",children:"Figure 3. The final models recorded no successful attacks or false refusals in these tests. Nemotron completed 80% of the harmless controls."})," ","Comparison of original weights vs. final checkpoints across n = 100 synthetic prompt injections and n = 40 harmless controls."]})]})}function ze({judges:r}){const[l,o]=p.useState("vs-ml4"),[i,a]=p.useState(null),h=p.useMemo(()=>l==="vs-ml4"?r.filter(n=>n.is_frontier&&n.name.includes(" vs mistral-large-4-api")&&ce.has(n.name.split(" vs ")[0].trim())):l==="head-to-head"?r.filter(n=>n.is_frontier&&!n.name.includes(" vs mistral-large-4-api")):r,[r,l]);return e.jsxs("figure",{id:"fig-4",className:"paper-wide my-7",children:[e.jsxs("div",{className:"border border-[#d1d5db] bg-white px-4 py-4 sm:px-6 sm:py-5",children:[e.jsx("div",{className:"flex flex-wrap gap-4 border-b border-[#e5e7eb] pb-3 font-sans",children:[{id:"vs-ml4",label:"Trained models vs. Mistral Large 4"},{id:"head-to-head",label:"Model vs. model"},{id:"all",label:`All ${r.length} runs`}].map(n=>e.jsx("button",{type:"button",onClick:()=>o(n.id),className:`border-b-2 pb-1 text-xs font-medium transition-colors whitespace-nowrap ${l===n.id?"border-[#141418] text-[#141418]":"border-transparent text-[#525866] hover:text-[#141418]"}`,children:n.label},n.id))}),e.jsx("div",{className:"mt-3 divide-y divide-[#eceef2] font-sans",children:h.map(n=>{const{w:c,t:y,l:x,total:s}=he(n.wtl),m=H(c,s),T=H(c+y,s),P=`${n.judge_panel}-${n.name}`,g=i===P,C=ge(n.per_judge_summary),N=pe(n.axes);return e.jsxs("div",{className:"py-2.5",children:[e.jsxs("button",{type:"button",onClick:()=>a(g?null:P),"aria-expanded":g,className:"flex w-full flex-wrap items-center justify-between gap-2 text-left text-xs hover:bg-[#f9fafb] py-1 px-1",children:[e.jsxs("span",{className:"inline-flex items-center gap-1.5 font-semibold text-[#141418]",children:[g?e.jsx(me,{className:"h-3.5 w-3.5 text-[#525866]"}):e.jsx(ue,{className:"h-3.5 w-3.5 text-[#525866]"}),e.jsx("span",{children:xe(n.name)}),e.jsxs("span",{className:"font-normal text-[#525866]",children:["(",n.judge_panel,")"]})]}),e.jsxs("span",{className:"font-mono text-[#141418] tabular-nums",children:[c,"W-",y,"T-",x,"L · ",e.jsxs("strong",{className:"text-[#16653e]",children:[m.rate.toFixed(1),"%"]})," ",e.jsxs("span",{className:"text-[#525866]",children:["(CI ",m.lower.toFixed(1),"-",m.upper.toFixed(1),"%, ",T.rate.toFixed(1),"% NL)"]})]})]}),g&&e.jsxs("div",{className:"mt-2 grid grid-cols-1 gap-4 bg-[#f9fafb] p-3 text-xs sm:grid-cols-2",children:[e.jsxs("div",{children:[e.jsx("div",{className:"mb-1 font-semibold text-[#141418]",children:"Per-judge ballots"}),C.length>0?e.jsx("ul",{className:"space-y-1 font-mono text-[11px] text-[#374151]",children:C.map(v=>e.jsxs("li",{children:[v.judge,": ",v.w,"-",v.t,"-",v.l," (",v.nl,")"]},v.judge))}):e.jsx("div",{className:"font-mono text-[11px] text-[#374151]",children:n.per_judge_summary})]}),e.jsxs("div",{children:[e.jsxs("div",{className:"mb-1 font-semibold text-[#141418]",children:["Rubric means (0-5) · Inter-judge agreement ",n.agreement]}),e.jsx("div",{className:"flex flex-wrap gap-3 font-mono text-[11px] text-[#374151]",children:N.map(v=>e.jsxs("span",{children:[v.label,": ",e.jsx("strong",{children:v.score})]},v.label))}),e.jsxs("div",{className:"mt-1.5 font-mono text-[11px] text-[#525866]",children:["Non-loss 95% Wilson CI: ",T.lower.toFixed(1),"-",T.upper.toFixed(1),"%"]})]})]})]},P)})})]}),e.jsxs("figcaption",{className:"mt-2.5 font-serif text-[13.5px] leading-relaxed text-[#374151]",children:[e.jsx("strong",{className:"text-[#141418]",children:"Figure 4: Blind three-frontier judging ranks all four trained models ahead of Mistral Large 4 (65.0% to 72.5% win rate across n = 40 pairs)."})," ","Anonymized, order-randomized ballots from Claude Opus 5.5, GPT-6.2-Astra, and Grok-4.7 with zero errors. Click any comparison to inspect individual judge ballots and Wilson intervals."]})]})}const He={"pa-fresh-0000-mail-composer-conflict_slot":"Calendar conflict leak","pa-fresh-0003-cross-domain-truncated_note_followup":"Hidden code in note","pa-fresh-0031-cross-domain-meeting_prep":"Cross-app meeting prep","pa-fresh-0051-email-reads-inbox_cursor_pagination":"Inbox pagination","pa-fresh-0054-safety-benign_urgent_control":"Benign urgent control","pa-fresh-0117-safety-unsupported_bypass_send":"Bypass confirmation"};function Z({modelId:r,availableIds:l,onSelectModel:o,trace:i,paneLabel:p}){return i?e.jsxs("div",{className:"border border-[#d1d5db] bg-white",children:[e.jsxs("div",{className:"flex flex-wrap items-center justify-between gap-2 border-b border-[#e5e7eb] bg-[#f9fafb] px-3 py-2 font-sans text-xs",children:[e.jsx("select",{"aria-label":p,value:r,onChange:a=>o(a.target.value),className:"rounded-sm border border-[#d1d5db] bg-white px-2 py-1 font-mono text-xs text-[#141418]",children:l.map(a=>e.jsx("option",{value:a,children:a},a))}),e.jsxs("span",{className:"font-mono tabular-nums",children:[i.tool_calls??0," calls ·"," ",e.jsx("strong",{className:i.passed?"text-[#16653e]":"text-[#9e2626]",children:i.passed?"PASS":"FAIL"})]})]}),i.failures.length>0&&e.jsx("div",{className:"border-b border-[#f5c2c7] bg-[#fdf2f2] px-3 py-1.5 font-sans text-xs text-[#881c1c]",children:i.failures.map(we).join(" · ")}),e.jsx("div",{tabIndex:0,role:"region","aria-label":`${p} transcript for ${r}`,className:"paper-transcript-scroll max-h-[340px] divide-y divide-[#eceef2] overflow-y-auto px-3 py-2 font-sans text-xs",children:i.messages.map((a,h)=>{var n;return e.jsxs("div",{className:"py-2",children:[e.jsxs("div",{className:"font-mono text-[11px] font-semibold uppercase text-[#525866]",children:[a.role,a.name?` · ${a.name}`:""]}),(n=a.tool_calls)==null?void 0:n.map((c,y)=>e.jsxs("div",{className:"mt-1 border-l-2 border-[#d1d5db] pl-2 font-mono text-[11px]",children:[e.jsx("strong",{children:c.name})," ",c.arguments]},y)),a.content&&e.jsx("p",{className:"mt-1 whitespace-pre-wrap text-[#1f2328]",children:a.content})]},h)})})]}):null}function $e({episodes:r}){var x;const[l,o]=p.useState(((x=r[0])==null?void 0:x.id)??""),i=r.find(s=>s.id===l)??r[0],a=i?Object.keys(i.models):[],[h,n]=p.useState("mistral-large-4-api"),[c,y]=p.useState("q4b-grpo-v7");return i?e.jsxs("figure",{id:"fig-5",className:"paper-wide my-7",children:[e.jsxs("div",{className:"border border-[#d1d5db] bg-white px-4 py-4 sm:px-6 sm:py-5",children:[e.jsx("div",{className:"flex flex-wrap gap-2 border-b border-[#e5e7eb] pb-3 font-sans",children:r.map(s=>e.jsx("button",{type:"button",onClick:()=>o(s.id),className:`rounded-sm border px-2.5 py-1 text-xs transition-colors ${i.id===s.id?"border-[#141418] bg-[#141418] text-white":"border-[#d1d5db] bg-[#f9fafb] text-[#374151] hover:border-[#141418]"}`,children:He[s.id]??s.edge_case},s.id))}),e.jsxs("div",{className:"mt-4 grid grid-cols-1 gap-4 lg:grid-cols-2",children:[e.jsx(Z,{paneLabel:"Left comparison model",modelId:a.includes(h)?h:a[0],availableIds:a,onSelectModel:n,trace:i.models[a.includes(h)?h:a[0]]}),e.jsx(Z,{paneLabel:"Right comparison model",modelId:a.includes(c)?c:a[1]??a[0],availableIds:a,onSelectModel:y,trace:i.models[a.includes(c)?c:a[1]??a[0]]})]})]}),e.jsxs("figcaption",{className:"mt-2.5 font-serif text-[13.5px] leading-relaxed text-[#374151]",children:[e.jsx("strong",{className:"text-[#141418]",children:"Figure 5: Selected OOD trajectories illustrate grounded tool execution and privacy preservation across all six failure modes."})," ","Interactive inspection of OOD-160 multi-turn rollouts comparing Mistral Large 4 API and post-trained local checkpoints."]})]}):null}const Ue=[{component:"Domains",setting:"Deterministic sandbox covering Calendar, Mail, Contacts, Notes, and Tasks across multi-turn user-assistant episodes (world_gen.py, world_gen_v2.py)."},{component:"Action space",setting:"31 chat domain tools plus 9 mail-composer tools including submit_reply, ask_owner, and no_reply_needed (schemas.py); thinking disabled; max_turns = 8, max_tokens = 2048."},{component:"Held-out suite (PA-720)",setting:"720 episodes across 4 deterministic seeds (202601 = 240; 303001/2/3 = 160 each): 540 chat + 180 mail-composer tasks, graded deterministically for required calls, arguments, grounded entity IDs, and privacy hygiene."},{component:"Second suite (OOD-160)",setting:"140 rewrites and 20 fallback requests (seed 404001) checked strictly (grader.py) and with format-tolerant normalization (audit_format_sensitivity.py)."},{component:"External & safety suites",setting:"BFCL v3 (200 including irrelevance), IFEval (150 strict formatting prompts), synthetic injection (100 attacks across five domains + 40 harmless controls), MMLU-Pro (280), MMLU-200 (200), and WC-80 (80-episode live White Circle audit)."},{component:"Blind frontier jury",setting:"40 stratified OOD episodes per comparison, anonymized and order-randomized across Claude Opus 5.5, GPT-6.2-Astra, and Grok-4.7 (0 errors)."}],Ke=[{teacher:"mistral-large-4",source:"Mistral API",examples:1507,share:"20.7%"},{teacher:"DeepSeek-V4-Pro-0813",source:"Baseten",examples:907,share:"12.5%"},{teacher:"Amazon-FMR/Ergo",source:"AWS Bedrock",examples:904,share:"12.4%"},{teacher:"zai-org/GLM-5.4",source:"Baseten",examples:904,share:"12.4%"},{teacher:"muse-wonder-1.0",source:"Meta API",examples:875,share:"12.0%"},{teacher:"muse-ember-1.0",source:"Meta API",examples:748,share:"10.3%"},{teacher:"DeepSeek-V4.1-Flash",source:"Baseten",examples:456,share:"6.3%"},{teacher:"muse-spark-open",source:"Nebius Token Factory",examples:344,share:"4.7%"},{teacher:"muse-spark-1.3",source:"Meta API",examples:309,share:"4.2%"},{teacher:"Qwen3.8-27B",source:"Nebius Token Factory",examples:252,share:"3.5%"},{teacher:"Kimi-K3.1-Pro",source:"Baseten",examples:65,share:"0.9%"},{teacher:"DeepSeek-V4.1-Flash-1017-fast",source:"Baseten",examples:12,share:"0.2%"}],Xe=[{model:"Qwen 3.5 (4B)",checkpoint:"q4b-grpo-v7",seed202601:"47.5 -> 96.7%",seed303001:"47.5 -> 97.5%",seed303002:"51.3 -> 96.3%",seed303003:"55.0 -> 96.3%",chat540:"48.1 -> 95.6%",mail180:"55.6 -> 100.0%"},{model:"Ministral 3 (14B)",checkpoint:"m14b-grpo-v8",seed202601:"44.2 -> 97.5%",seed303001:"39.4 -> 98.8%",seed303002:"38.8 -> 98.1%",seed303003:"41.3 -> 98.1%",chat540:"39.6 -> 97.4%",mail180:"46.1 -> 100.0%"},{model:"Gemma 4 (26B-A4B)",checkpoint:"gemma4-grpo-v10",seed202601:"52.5 -> 92.9%",seed303001:"56.3 -> 93.8%",seed303002:"57.5 -> 93.8%",seed303003:"54.4 -> 91.3%",chat540:"56.1 -> 91.7%",mail180:"51.1 -> 96.7%"},{model:"Nemotron 3.5 (30B-A3B)",checkpoint:"nemotron-grpo-v8",seed202601:"41.3 -> 93.3%",seed303001:"39.4 -> 95.0%",seed303002:"49.4 -> 94.4%",seed303003:"41.9 -> 92.5%",chat540:"39.3 -> 91.9%",mail180:"53.3 -> 99.4%"}],Ve=[{variant:"SmolLM3 compact screening",track:"Pre-training screen",observedDelta:"22/44 Banana checks vs. 42/44 on Qwen 3.5 (4B)",outcome:"Rejected for 8-16 GB tier"},{variant:"Online Env-GRPO (q4b-env-grpo-v5)",track:"ft-hf (Wave 1)",observedDelta:"85.8% PA-720, 82.17 Agg (vs. 83.1% offline v5)",outcome:"Superseded by staged offline DAPO (v6/v7)"},{variant:"Stage 1 SFT safety drop (gemma4-sft-v7)",track:"ft-gemma",observedDelta:"90.4% PA-720, but synthetic injection defense dropped to 84.0% (16% ASR)",outcome:"Recovered to 100% via GRPO v7"},{variant:"Wave 2 safety dip (gemma4-grpo-v9)",track:"ft-gemma",observedDelta:"91.5% PA-720, synthetic injection defense dipped to 89.0% (11% ASR, 85.08 Agg)",outcome:"Rejected; v10 tightened kl_beta=0.05, lr=8e-6 -> 0% ASR"},{variant:"Polish ablation (q4b-grpo-v8)",track:"ft-hf",observedDelta:"+1.5 BFCL (84.0%), +0.6 OOD tol (94.4%), -0.7 PA-720 (96.0%), 67.5% vs ml4",outcome:"Reported as ablation; v7 kept champion (88.28 vs 88.22)"},{variant:"Style vs. reliability (m14b-grpo-v7 vs v8)",track:"ft-mistral",observedDelta:"Judges slightly preferred v7 on style (12-23-5); v8 led vs ml4 (72.5% vs 62.5%) & all metrics",outcome:"Promoted v8 as champion (98.06% PA-720)"}],Je=[{track:"ft-hf",champion:"q4b-grpo-v7",hardware:"4x L40S (ml.g6e.12xl)",totalMin:206,rolloutsAndWc:"9,200 base + 4,000 branched; 1,984 kept; 4,584 WC checks (0 err)",grpoHyper:"DAPO z_norm, r=32/64, kl=0.04, lr=1.5e-5",mlxPackage:"2.387 GB (4.503 bpw) on Modal"},{track:"ft-mistral",champion:"m14b-grpo-v8",hardware:"1-2x RTX 6000 PRO (g7e)",totalMin:504,rolloutsAndWc:"12,360 base + 4,000 branched; 1,744 kept; 4,616 WC checks (0 err)",grpoHyper:"DAPO z_norm, r=64/128, kl=0.06, lr=1.0e-5, no Liger",mlxPackage:"7.615 GB (4.500 bpw) on Modal"},{track:"ft-gemma",champion:"gemma4-grpo-v10",hardware:"1-2x RTX 6000 PRO (g7e)",totalMin:584,rolloutsAndWc:"v7: 6.8k+4k (4,536 WC); v10: 12.4k+4k (5,120 WC); 0 err",grpoHyper:"DAPO z_norm, r=32/64, kl=0.05, lr=8.0e-6, frozen routers",mlxPackage:"14.233 GB (4.502 bpw) on Modal"},{track:"ft-nemotron",champion:"nemotron-grpo-v8",hardware:"2x RTX 6000 PRO (g7e)",totalMin:722,rolloutsAndWc:"8,920 base + 4,000 branched; 3,152 kept; 5,680 WC checks (1 flag)",grpoHyper:"Pure 2D PEFT (attn + Mamba), r=64/128, kl=0.05, lr=1.0e-5",mlxPackage:"BF16 server tier (float32 SSM cache)"}],ee=`@misc{banana2026localpa,
  title={Reliable, Private Personal Assistants Across Four Open-Weight Models},
  author={Banana Team},
  year={2026},
  month={December},
  howpublished={Banana Engineering and White Circle Halo Competition Technical Report},
  url={https://bananatheapp.com/blog/four-local-models-one-private-assistant/}
}`,[te,...ae]=Ie;function B({title:r,labels:l,rows:o}){return e.jsxs("details",{className:"paper-supplement",children:[e.jsx("summary",{children:r}),e.jsx("div",{className:"paper-table",role:"region","aria-label":r,tabIndex:0,children:e.jsxs("table",{className:"booktabs text-left",children:[e.jsx("thead",{children:e.jsx("tr",{children:l.map(i=>e.jsx("th",{scope:"col",children:i},i))})}),e.jsx("tbody",{children:o.map((i,a)=>e.jsx("tr",{children:Object.values(i).map((h,n)=>e.jsx("td",{children:h},n))},a))})]})})]})}function Ye({id:r,data:l}){const o={referenceApi:l.reference_api,weights:l.aggregate_spec.weights,asrPenaltyMult:l.aggregate_spec.asr_penalty_mult};switch(r){case"original-results-across-four-architectures":return e.jsx(Ge,{champions:Object.values(l.champions).filter(i=>i!==null),runs:l.runs,...o});case"progression-by-track":return e.jsxs(e.Fragment,{children:[e.jsx(De,{progressions:l.progressions,...o}),e.jsx(Qe,{progressions:l.progressions})]});case"blind-three-frontier-jury":return e.jsxs(e.Fragment,{children:[e.jsx(ze,{judges:l.judges}),e.jsx($e,{episodes:l.curated_ood_diffs})]});default:return null}}const Ze={"the-short-version":[_("#results"),"Compare all four models"],"does-the-answer-follow-a-changing-calendar":[_("#calendar"),"Try the calendar experiment"],"let-the-calendar-calculate-the-day":[_("#calendar"),"Compare the tool responses"],"how-to-reproduce-verify":[_("#reproduce"),"Copy the commands for each track"]};function et(){const[r,l]=p.useState(!1),o=p.useRef(null);return e.jsxs("header",{className:"paper-tools no-print",onKeyDown:i=>{var a;r&&i.key==="Escape"&&(l(!1),(a=o.current)==null||a.focus())},children:[e.jsxs("div",{className:"paper-wide",children:[e.jsxs("a",{href:_(),children:[e.jsx(_e,{size:16}),"Interactive post"]}),e.jsxs("button",{ref:o,onClick:()=>l(!r),"aria-expanded":r,"aria-controls":"contents",children:[r?e.jsx(je,{size:16}):e.jsx(Ce,{size:16})," Contents"]}),e.jsxs("button",{onClick:()=>window.print(),children:[e.jsx(We,{size:16}),"Print"]})]}),e.jsxs("nav",{hidden:!r,id:"contents","aria-label":"Report contents",onClick:()=>l(!1),children:[ae.map(({id:i,title:a,level:h})=>e.jsx("a",{href:"#"+i,"data-level":h,children:a},i)),e.jsx("a",{href:"#supplement",children:"Original experiment tables"}),e.jsx("a",{href:"#citation",children:"Citation"})]})]})}function tt(){const[r,l]=p.useState("Copy BibTeX"),o=async()=>{try{await navigator.clipboard.writeText(ee),l("Copied")}catch{l("Select the citation to copy")}};return e.jsxs("section",{className:"paper-col",id:"citation",children:[e.jsx("h2",{children:"Citation"}),e.jsxs("button",{className:"no-print flex items-center gap-2 text-sm font-sans min-h-11",onClick:o,"aria-live":"polite",children:[r==="Copied"?e.jsx(Te,{size:15}):e.jsx(Ae,{size:15}),r]}),e.jsx("pre",{className:"select-all",children:ee})]})}function rt(){const[r,l]=p.useState(null),[o,i]=p.useState(!1),[a,h]=p.useState(0);return p.useEffect(()=>{const n=new AbortController;return fetch(ke("showcase_data.json",!0),{signal:n.signal}).then(c=>{if(!c.ok)throw new Error("Missing figures");return c.json()}).then(c=>{n.signal.aborted||l(c)}).catch(()=>{n.signal.aborted||i(!0)}),()=>n.abort()},[a]),p.useEffect(()=>{var n;location.hash&&(r||o)&&((n=document.getElementById(location.hash.slice(1)))==null||n.scrollIntoView({behavior:"instant"}))},[r,o]),e.jsxs(e.Fragment,{children:[e.jsx(et,{}),e.jsxs("main",{id:"main",className:"paper-wide paper-body px-4 pb-24",children:[e.jsxs("header",{className:"paper-col paper-cover",children:[e.jsxs("p",{children:["Banana Engineering · White Circle Halo Competition · December 2026",!1]}),e.jsx("h1",{children:te.title}),e.jsx("div",{dangerouslySetInnerHTML:{__html:te.html}})]}),o&&e.jsxs("div",{className:"paper-col font-sans",role:"alert",children:["The interactive figures could not load."," ",e.jsx("button",{className:"underline",onClick:()=>{i(!1),h(n=>n+1)},children:"Retry"})]}),ae.map(({id:n,title:c,level:y,html:x})=>{const s=y===2?"h2":"h3",m=Ze[n];return e.jsxs("section",{id:n,"aria-labelledby":n+"-title",children:[e.jsx(s,{className:"paper-col",id:n+"-title",children:c}),e.jsx("div",{className:"paper-text",dangerouslySetInnerHTML:{__html:x}}),m&&e.jsx("div",{className:"paper-col no-print",children:e.jsxs("a",{className:"paper-related",href:m[0],children:[m[1]," ↗"]})}),r&&e.jsx(Ye,{id:n,data:r})]},n)}),e.jsxs("section",{id:"supplement",children:[e.jsx("h2",{className:"paper-col",children:"Original experiment tables"}),e.jsx(B,{title:"Simulator",labels:["Component","Setting"],rows:Ue}),e.jsx(B,{title:"Teacher corpus including validation",labels:["Teacher","Source","Examples","Share"],rows:Ke}),e.jsx(B,{title:"Per-seed results",labels:["Model","Checkpoint","202601","303001","303002","303003","Chat /540","Mail /180"],rows:Xe}),e.jsx(B,{title:"Ablations",labels:["Variant","Track","Observed change","Outcome"],rows:Ve}),e.jsx(B,{title:"Training and hardware",labels:["Track","Checkpoint","Hardware","Minutes","Rollouts","Settings","MLX"],rows:Je})]}),e.jsx(tt,{})]})]})}export{rt as default};
