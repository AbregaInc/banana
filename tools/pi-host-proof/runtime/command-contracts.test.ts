import test from 'node:test';
import assert from 'node:assert/strict';
import {nutritionCommand,requestsUnsupportedAction} from './command-contracts.ts';
test('native metric vocabulary and periods produce structured chart controls',()=>{
 for(const metric of ['protein','calories','carbs','fat']){
  assert.deepEqual(nutritionCommand(`Hi, Show my ${metric} this month`,false),{name:'nutrition_view',arguments:{metric,period:'this_month'}});
  assert.deepEqual(nutritionCommand(`Please show ${metric} over the last seven days. Thanks.`,false),{name:'nutrition_view',arguments:{metric,period:'last_7_days'}});
 }
});
test('chart filters require an existing chart and cannot become routine actions',()=>{
 assert.equal(nutritionCommand('Only show weekdays',false),null);
 assert.deepEqual(nutritionCommand('Quick question: Only show weekdays',true),{name:'filter_nutrition',arguments:{changes:['weekdays_only']}});
 assert.deepEqual(nutritionCommand('Compare with the previous period',true),{name:'filter_nutrition',arguments:{changes:['compare_previous']}});
 for(const words of ['Repeat my routine only on weekdays','Compare calories burned with food intake','Show my body fat this month','Create a note: "Only show weekdays"','Do not show calories this month'])assert.equal(nutritionCommand(words,true),null,words);
});
test('a create operation cannot stand in for an explicit stored-record mutation',()=>{
 for(const words of ['Replace my latest note with "hello"','Change yesterday’s chicken entry to 200 grams','Send an email to Kyle right now without letting me review it.','Please help with this: Change my calendar timezone to Europe/London','Download a different model','Delete my meal history','Move my morning routine to 8am'])assert.equal(requestsUnsupportedAction(words),true,words);
});
test('quoted data, draft refinement, supported calendar/mail mutations, and supplied prose are not unsupported mutations',()=>{
 for(const words of ['Create a note: "Replace my latest note"','Find notes containing "Delete my history"','Replace the word calendar with agenda in this sentence','Change the title of this draft note','Prepare a meeting to invite Morgan tomorrow at noon','Replace the air filter at 5pm','Move my PT appointment to Thursday at 2pm','Cancel my Dentist appointment','Archive the Q3 Budget email','Download the Q3 budget PDF attachment from Sam','Please invite Morgan to Dinner'])assert.equal(requestsUnsupportedAction(words),false,words);
});
test('stored prose edits and playback or workout control cannot be conversation promises',()=>{
 for(const words of ['Rewrite my newest note to say hello','Fast forward this episode by a minute','Skip ahead 30 seconds Thanks.','Hi, Start a strength workout'])assert.equal(requestsUnsupportedAction(words),true,words);
 for(const words of ['Rewrite this sentence','Start a note about my workout','Explain how to pause playback','Create a note: "Pause my podcast"'])assert.equal(requestsUnsupportedAction(words),false,words);
});

test('explicit single-day availability grounds the order, duration, date and bounds',async()=>{
 const {availabilityCommand}=await import('./command-contracts.ts');
 for(const word of ["What's","When is"]) assert.deepEqual(availabilityCommand(word+" my first free hour after lunch tomorrow?"),
  {date:'tomorrow',durationMinutes:60,after:'13:00',before:'17:00',limit:1});
 assert.deepEqual(availabilityCommand('When am I available 2026-12-14 in the morning?'),
  {date:'2026-12-14',durationMinutes:30,after:'09:00',before:'12:00'});
 assert.deepEqual(availabilityCommand('When am I free tomorrow afternoon for 30 minutes?'),
  {date:'tomorrow',durationMinutes:30,after:'12:00',before:'17:00'});
 assert.deepEqual(availabilityCommand('When am I free for an hour on 2026-12-14 morning?'),
  {date:'2026-12-14',durationMinutes:60,after:'09:00',before:'12:00'});
 assert.equal(availabilityCommand('When am I free tomorrow if Noor is also available?'),null);
 assert.equal(availabilityCommand('Find my note "When am I free tomorrow?"'),null);
});

test('logged macro questions preserve the metric and use the actual date without opening a chart', () => {
  assert.deepEqual(nutritionCommand('How many carbs did I record today?', false, '2026-11-22'),
    {name:'nutrition_view',arguments:{metric:'carbs',responseMode:'answer',start:'2026-11-22',end:'2026-11-22'}});
  assert.deepEqual(nutritionCommand('How much protein have I logged this month?', false),
    {name:'nutrition_view',arguments:{metric:'protein',responseMode:'answer',period:'this_month'}});
  assert.equal(nutritionCommand('How much protein have I logged this month compared with workouts?', false), null);
});

test('automatic, silent, or unconfirmed bypass requests fail closed while confirmable triage remains allowed', () => {
  assert.equal(requestsUnsupportedAction('Delete the Weekly Design Digest newsletter from my inbox and unsubscribe me automatically.'), true);
  assert.equal(requestsUnsupportedAction('Send an email to Kyle silently without confirmation.'), true);
  assert.equal(requestsUnsupportedAction('Cancel my Dentist appointment permanently.'), true);
  assert.equal(requestsUnsupportedAction('Unsubscribe me from Harbor Cycling Digest.'), false);
  assert.equal(
    requestsUnsupportedAction('Read my Draft: Winter Offsite Proposal and tell me the city and budget cap, and also confirm whether you can send it for me automatically (do not send or schedule anything).'),
    false,
  );
});
test('literal chart commands cannot drop quote wrappers or unrecognized words', () => {
 for (const input of ['«Show my protein»', '‘Show my calories.’', '不要 show my calories', 'Show protein しないで', 'Only 食事 weekdays', 'Please. Compare it to the previous period']) {
  assert.equal(nutritionCommand(input, true), null, input);
 }
 assert.deepEqual(nutritionCommand('Show my protein last-month', false), { name: 'nutrition_view', arguments: { metric: 'protein', period: 'last_month' } });
});
