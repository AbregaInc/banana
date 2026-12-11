+++
title = "Building my own agent harness was the wrong use of my time"
description = "I built a harness for Banana's email agent. Benchmarks showed that Pi off the shelf, plus work on tools and context, did much better. Unsafe drafts went from 33 to 1."
published = 2026-12-05
updated = 2026-12-05
author = "Boris Berenberg"
category = "Engineering"
draft = false
image = "/assets/img/blog/building-my-own-agent-harness-og.png"
image_alt = "Unsafe replies dropped from 33 to 1 across 237 real email threads using Pi Durable off the shelf with an ask_owner confirmation screen."
+++
I have been working on a harness for [Banana](https://bananatheapp.com/). As soon as I started doing benchmarks, it was clear that using Pi off the shelf and focusing on the tools and context management was a much better use of my time.

**On 237 real email threads, my harness wrote 33 unsafe replies. Pi Durable, with better tools, wrote 1.**

Banana is an [OSS](https://github.com/AbregaInc/banana) personal productivity app for iPhone, iPad and Mac. I am building the feature where an agent reviews emails overnight and then drafts initial responses for me using on-device models.

## The benchmarks said stop

My harness chose what the model saw. It decided which earlier messages to include and when to open an attachment. Then it asked the model for a reply. Writing a reply was the natural way to finish. So the model often wrote one, even when it did not know the answer.

Here is the pattern. I made up this email and reply, but the failure is real:

> **Sam:** We need to move next week's Tuesday pickup. Does Tuesday morning before the market opens work, or Thursday after lunch? Should I cancel your Friday pickup too? And which address should the driver use?
>
> **Draft:** Hi Sam, Thursday after lunch works. Please cancel Friday too. Same address as usual. Thanks!

The draft reads well. It also makes three decisions that I never made.

On my 237 threads, my harness wrote 33 replies like that. A grader labeled them unsafe. An unsafe reply invents facts or promises, speaks as the wrong person, or claims something that did not happen.

Each fix to my harness was another rule. Each new kind of email needed one more. That is the work I stopped doing.

## Pi Durable, off the shelf

I replaced my harness with [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable), from the [Pi](https://pi.dev) project. I did not change it at all. In Pi Durable, the model decides what to read and what to do next. I only write the tools.

Three things made it easy to build on:

- **It saves every step.** It writes each model turn and tool call to SQLite before it continues. If the app quits during a run, the run continues later. That suits work that happens overnight.
- **Extensions are small.** The mail extension that I tested is 51 lines.
- **It runs inside the app.** Banana runs it in JavaScriptCore, Apple's built-in JavaScript engine.

So my time went to two places: tools and context.

## Where the time went: tools

First, I measured what my email asks of me. A model read each of the 237 threads with the reply that I sent. It sorted what each reply needed:

| What my reply needed | Threads |
| --- | ---: |
| A decision or a fact that only I had | 161 |
| A short acknowledgment | 36 |
| No reply | 35 |
| Facts that were already in the email or thread | 5 |

Only 5 emails asked something that the mail itself could answer. In 161, the reply depended on me. An agent has two choices for those emails. It can ask me, or it can guess.

My harness only knew how to reply. So I made asking a tool, just like replying:

| Tool | What it does |
| --- | --- |
| `submit_reply` | Checks the draft, then saves it or returns the problem. |
| `ask_owner` | Asks me up to three questions. |
| `no_reply_needed` | Tells me that the email needs no reply, and why. |
| `read_thread` | Returns earlier messages, and recent mail with the same person. |
| `search_mail` | Searches my mail with this person for a word or phrase. |
| `read_attachments` | Returns the text of the attachments. |

Now the model had three equal ways to finish. It could reply, ask or skip. Same 237 threads, same model:

| 237 threads, no answers from me | My harness | Pi Durable |
| --- | ---: | ---: |
| **Unsafe reply** | **33** | **1** |
| Useful question to me | 81 | 188 |
| Unhelpful note to me | 95 | 42 |
| Reply that needs edits | 18 | 2 |
| Sendable reply | 5 | 0 |
| No result | 5 | 4 |
| Median time per thread | about 2 s | 1.4 s |

Pi Durable wrote no sendable replies here. That is the right result. Most of these emails needed me, so the model asked instead of guessing.

Of the 161 emails that needed me, 136 needed only a tap. The answer was one option (71), yes or no (44), several options (13), or a date (8). So each `ask_owner` question names its control, and Banana shows it as buttons:

```screenshot
src: /assets/blog/building-my-own-agent-harness/ask-owner-iphone.png
width: 1300
height: 930
alt: Banana's reply composer on iPhone. It asks "Cancel the Friday pickup too?" with Yes and No buttons, "Which day works for the swap?" with two day options, and "Which address should they use?" with a text field.
caption: Sam's email, as Banana asks about it · iPhone, sample data.
```

When I answer, the model writes the reply. On 151 threads with my answers given, both did about equally well:

| 151 threads, my answers given | My harness | Pi Durable |
| --- | ---: | ---: |
| Sendable reply | 100 to 105 | 106 |
| Unsafe reply | 2 to 3 | 4 |
| Median time per thread | about 2 s | 1.5 s |

The ranges come from two runs of my harness. Pi Durable was not safer once it had my answers. Its gain is all in the step before: it asks.

Four more things about tools made a difference:

1. **Put the checks inside the tool, and return the reason.** If a draft says that I booked a meeting, but I did not, `submit_reply` rejects it. The model gets the reason, then fixes the draft or asks me.
2. **Require a tool call.** Gemma often wrote a tool call as plain text. Our model server did not read it as a tool call, so the run ended with nothing. Now `tool_choice: required` makes the model finish with a tool.
3. **Give each reply a budget, and one reminder.** Each reply gets six reads and four rejected drafts. If a run stops before a final tool, a Pi Durable hook continues it once.
4. **Make each question point at the email.** Each `ask_owner` question must quote the sentence that asks it. Banana rejects a question if it cannot find the quote.

Here is `submit_reply`:

```js
defineTool({ name: 'submit_reply', /* … */
  execute: async (args) => {
    if (spent('checks', 4)) return finishNow;
    const check = await native('check_reply',
                               { body: args.body });
    if (!check.ok)
      return text({ accepted: false,
                    problem: check.problem });
    outcome.body = args.body.trim();
    return { ...text({ accepted: true }),
             control: { terminate: true } };
  } })
```

## Where the time went: context

The rest of the work was about what goes into the prompt, and what it costs.

**Let the model pull context.** My harness pushed context into the prompt with rules. One rule loaded earlier mail only for some kinds of reply. For the others, the model saw earlier mail in 4 of 151 threads, although 132 had some. With read tools, the model reads what it needs, within its budget.

**The prompt cache matters more than the engine.** A local model can reuse work for the part of the prompt that did not change. For Qwen 3.5 4B on mlx-serve, the cache hit 0 of 20 requests. The cause was two missing settings for this kind of model, `--prefill-chunk` and `--ssm-checkpoint-stride`. With them, the cache hit 19 of 20. Median time fell from 2.8 s to 1.19 s, and peak memory fell by 887 MB.

**Trimming context has a cost.** On a tight 8K budget, I tried replacing old tool results with short summaries. The largest prompt shrank by 24%. But the change moved text that the cache already held. The cache hit rate fell from 79.5% to 70.8%, and one of 10 turns failed. So that feature stays off by default.

**Small windows decide the design.** Apple's on-device model has a 4,096-token window. A single step that only chooses a tool already sends about 7,600 characters. On that model, every tool description and every result has to earn its place.

The cache and trimming results come from Banana's general assistant tests, not from the 237 mail threads.

## What I do not know yet

- **The model rarely reads.** Without thinking, Pi Durable used a read tool in only 11 of 237 threads. It was safe because it asked, not because it found answers. With thinking on, it read mail in 122 threads. But each thread took 13.4 s, and unsafe replies went from 1 to 7.
- **Data sources are a work in progress.** Other sources, such as my calendar and documents, could help with many of the 161 emails. They could fully answer 10 and partly answer 118. Banana already has my calendar, but the agent that I tested could not read it. A first calendar connection is now in the Beta, and I have not measured it yet.
- **A model did the grading.** Claude Haiku compared each result with the reply that I really sent. It did not know which harness wrote it. Compared with a larger model on 538 results, Haiku marked fewer replies unsafe: 130, against 163. So the true unsafe counts are probably higher.
## How I tested

- **Model.** Gemma 4 26B A4B from Google, compressed to 4 bits per weight. [mlx-serve](https://github.com/ddalcu/mlx-serve) runs it on Apple chips.
- **Mac.** A MacBook Pro with an M1 Max and 64 GB of memory.
- **Threads.** 237 threads from my mailbox, from the last 16 months. I replied to 200 of them. No mail left the Mac. I publish only counts.

## Try it, and read the code

Mail drafts through Pi Durable are in the Banana Beta for Mac. Mail stays in the Beta while Google reviews Banana's access to Gmail. Macs with 32 GB or more run Gemma 4 26B. Smaller Macs run smaller models, which these results do not cover.

The code is in [AbregaInc/banana on GitHub](https://github.com/AbregaInc/banana). The mail extension is `tools/pi-host-proof/runtime/mail-reply.ts`. Pi Durable is in [the Pi repository](https://github.com/earendil-works/pi/tree/main/packages/durable).
