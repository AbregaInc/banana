import test from 'node:test';
import assert from 'node:assert/strict';
import {asksAboutPastMeetings,asksForMailAnalysis,asksToFindMail,correctCountingTypos,directPageCommand,directConversationCommand,hideQuotedData,meetingHistoryQuery,searchWithoutCourtesy,startsNewSubject} from './request-language.ts';
test('direct navigation grammar applies to every page and polite wrappers',()=>{
 for(const page of ['plan','workouts','nutrition','notes','routines','library','review','assistant','settings']){
  for(const command of [`Open ${page}`,`Hello, please open the ${page} page.`,`Could you take me to ${page}?`,`Please help with this: Open ${page}`,`Show the ${page} screen, thank you.`])assert.equal(directPageCommand(command),page,command);
 }
});
test('navigation shortcut does not execute negation, quoted commands or compound actions',()=>{
 for(const command of ['Do not open Notes','Create a note: "Open Notes"','Search for Open Notes','Open Notes and delete them','If I ask later, open Notes','Show my notes','Open Notes tomorrow','Please do not open Notes'])assert.equal(directPageCommand(command),null,command);
});
test('quoted data is hidden only from capability selection',()=>{
 assert.equal(hideQuotedData('For context, "Ask about the deadline". Do not create a note.'),'For context, [quoted text]. Do not create a note.');
 assert.equal(hideQuotedData('Create a note: “Cancel my flight”'),'Create a note: [quoted text]');
});
test('courtesy removal preserves literal searches and standalone titles',()=>{
 assert.equal(searchWithoutCourtesy('training Thanks','Search for training Thanks.'),'training');
 assert.equal(searchWithoutCourtesy('project thank you','Find project, thank you.'),'project');
 assert.equal(searchWithoutCourtesy('Giving Thanks','Find "Giving Thanks"'),'Giving Thanks');
 assert.equal(searchWithoutCourtesy('Giving Thanks','Find “Giving Thanks”, please'),'Giving Thanks');
 assert.equal(searchWithoutCourtesy('Thanks','Find Thanks'),'Thanks');
 assert.equal(searchWithoutCourtesy('please','Find "please"'),'please');
});

test('conversation command grammar distinguishes new threads from quoted or negated data',()=>{
 for(const words of ['Start a new conversation','Please begin a fresh chat, thanks','Quick question: Open a new thread'])assert.equal(directConversationCommand(words),'new');
 for(const words of ['Do not start a new conversation','Create a note: "Start a new conversation"','Start a new conversation and delete the old one'])assert.equal(directConversationCommand(words),null);
});

test('asksToFindMail and asksForMailAnalysis separate search lookups from synthesis questions',()=>{
 for(const prompt of [
  'Search my emails for receipts',
  'Great, please search all of it',
  'Hey, can you check my emails for my flight confirmation?',
  'Look through my inbox for any travel confirmations',
  'Can you find any emails from Chase or Fidelity?',
  'Search my mailbox for tax documents from this year',
 ]){
  assert.equal(asksToFindMail(prompt),true,prompt);
  assert.equal(asksForMailAnalysis(prompt),false,prompt);
 }
 for(const prompt of [
  'Can you search my emails and help understand where I can possibly have any kind of financial accounts whether it’s a bank account or credit card or a IRA or 401(k) or HSA or anything else like that',
  'Check my email drafts: what city did I write in my Winter Offsite draft?',
  'Compare the two Roof Quote emails I received: which vendor is cheaper?',
  'What coupon code is in the Partner Promo Note email?',
 ]){
  assert.equal(asksForMailAnalysis(prompt),true,prompt);
  assert.equal(asksToFindMail(prompt),false,prompt);
 }
});

const pendingMailQuestion = {
 userText: '',
 replyText: 'I found no matching thread on this device.\nWhat is the subject of the email thread?',
 toolNames: [],
 history: 'The conversation history before this point was compacted into the following summary:\n## User Requests\n- When did I last email Omar from the climbing club?\n## Recent Decisions & Answers\n- What is the subject of the email thread?\nI found no matching thread on this device.\nWhat is the subject of the email thread?',
};
const calendarExchange = {
 userText: 'What is on my calendar on Friday?',
 replyText: 'Friday has Design review at 10:00 and Lunch with Omar at 12:30.',
 toolNames: ['day_plan'],
 history: 'What is on my calendar on Friday?\nFriday has Design review at 10:00 and Lunch with Omar at 12:30.',
};

test('a self-contained question in another domain starts a new subject',()=>{
 for(const words of ['How many times have I met with Noor?','How many meetings did I have with Noor Haddad last month?','Was Noor at any of my meetings last month?'])
  assert.equal(startsNewSubject(words,pendingMailQuestion),true,words);
 for(const words of ['Show my workouts this week','What is the weather forecast for tomorrow?','Find the email from Noor about the venue quote'])
  assert.equal(startsNewSubject(words,calendarExchange),true,words);
});

test('follow-ups, answers and returns to an earlier subject keep the conversation',()=>{
 for(const words of ['How many times have I met him?','And my meetings?','What about next week?','Move it to Friday','Same for Noor','Also check my calendar'])
  assert.equal(startsNewSubject(words,pendingMailQuestion),false,words);
 for(const words of ['the venue quote','Omar from the climbing club','Climbing club invoice'])
  assert.equal(startsNewSubject(words,pendingMailQuestion),false,words);
 assert.equal(startsNewSubject('Find the email from Noor about the venue quote',pendingMailQuestion),false,'same domain');
 assert.equal(startsNewSubject('When am I meeting Omar next?',pendingMailQuestion),false,'a person already in the conversation');
 assert.equal(startsNewSubject('Any emails from Omar about Friday?',calendarExchange),false,'words already in the conversation');
 assert.equal(startsNewSubject('Thanks, that is all',calendarExchange),false,'no domain named');
 assert.equal(startsNewSubject('What is on my calendar tomorrow?',{userText:'Hello',replyText:'Hi! How can I help?',toolNames:[],history:'Hello\nHi! How can I help?'}),false,'nothing to leave');
 assert.equal(startsNewSubject('Create a note: "my meetings with Noor"',pendingMailQuestion),true,'quoted words are data, the note is new');
});

test('meeting history questions name the person or keyword to search for',()=>{
 assert.deepEqual(meetingHistoryQuery('How many times have I met with Noor Haddad?'),{query:'Noor Haddad',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('how often do I meet Noor'),{query:'Noor',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('How many meetings have I had with Noor?'),{query:'Noor',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('How many times did I see “Noor”?'),{query:'Noor',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('When did I last meet Noor?'),{query:'Noor',asks:'last'});
 assert.deepEqual(meetingHistoryQuery('When was my last meeting with Noor Haddad?'),{query:'Noor Haddad',asks:'last'});
 for(const words of ['How many times have I met Noor this year?','How many times have I met Noor and Omar?','How many times have I met with the design team at the studio','How many emails did Noor send?','When is my next meeting with Noor?','How many times have I met with Noor in March?'])
  assert.equal(meetingHistoryQuery(words),null,words);
});

test('a counting word typed with one slip is read as the word; short words, other words and names stay as typed',()=>{
 assert.equal(correctCountingTypos('How manny times have i met with sam'),'How many times have i met with sam');
 assert.equal(correctCountingTypos('how ofen do I meet Noor'),'how often do I meet Noor');
 assert.equal(correctCountingTypos('When did I lsat see Noor'),'When did I last see Noor');
 assert.equal(correctCountingTypos('How many meetngs have I had wiht Noor'),'How many meetings have I had with Noor');
 for(const words of ['How man times have I met Noor?','How much money did I spend with Noor?','How is Manny doing?','Ask Manny how many times we met','When was the last time I saw Noor?','How many times have I met with Noor?'])
  assert.equal(correctCountingTypos(words),words,words);
});

test('meeting history questions with a misspelt word still name the person as typed',()=>{
 assert.deepEqual(meetingHistoryQuery('How manny times have i met with sam'),{query:'sam',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('how ofen do I meet Noor Haddad?'),{query:'Noor Haddad',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('How many tmes did I see Noor'),{query:'Noor',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('How many meetngs have I had wiht Noor?'),{query:'Noor',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('When did I lsat meet Noor?'),{query:'Noor',asks:'last'});
 assert.deepEqual(meetingHistoryQuery('How manny times have I met Manny?'),{query:'Manny',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('how manny times have i met manny'),{query:'manny',asks:'count'});
 assert.deepEqual(meetingHistoryQuery('How many times have I met with Manny?'),{query:'Manny',asks:'count'});
 for(const words of ['How man times have I met Noor?','How much money have I spent with Noor?','How is Manny doing?','How manny times have I met Noor this year?','How manny emails did Noor send?','When is my nxt meeting with Noor?'])
  assert.equal(meetingHistoryQuery(words),null,words);
});

test('past meeting questions are told apart from upcoming ones',()=>{
 for(const words of ['Have I ever met Noor?','How often have I had lunch with Noor?','When was the last time I saw Noor?','Did I meet Noor previously?','How ofen do I see Noor?','How manny times do I see Noor?'])assert.equal(asksAboutPastMeetings(words),true,words);
 for(const words of ['When is my next meeting with Noor?','Will I see Noor tomorrow?','Show upcoming meetings with Noor','Lunch with Noor','How ofen will I see Noor?','How is manny doing?','Can you list time blocks with Noor?'])assert.equal(asksAboutPastMeetings(words),false,words);
});
