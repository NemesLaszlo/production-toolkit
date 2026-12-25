# Document workflows

Some work takes days and has many hands on it: answering a request for proposal, checking a contract, handling a claim. A chat window
does not help much there. What helps is a line of stations. Each station has one small job for the model, a check, and a name of a
person.

This guide uses a request for proposal as the example, because it has everything: files from outside, a decision, a long
questionnaire, documents for a customer.

![Eight stations: intake, card, recommendation, go or no go, draft, approve, send, close. The model fills, recommends and drafts. People decide, approve and send. Questions to the customer lead back to the card](../diagrams/documents-stations.png)

## The stations

| Station | The model | The program | A person |
|---|---|---|---|
| **1. Intake** | | Reads mails and files with limits for size, number and depth. Keeps the originals unchanged. | Uploads, or pastes a mail |
| **2. Card** | Fills sections: customer, goal, dates, requirements, risks. Each with the place where it stands. | Checks dates and numbers. Empty stays empty. | Corrects |
| **3. Recommendation** | Similar work, missing skills, questions that are open | [Searches](rag.md) and [matches](matching.md) | |
| **4. Go or no go** | | Counts the votes, and checks the rights again at that moment | Two people from different teams |
| **5. Draft** | Answers, texts for slides, a letter, in the language of the request | Fills the files of the customer and your templates | Edits |
| **6. Approve** | | Creates the final files. A change afterwards cancels the approval. | Reads the files that will be sent |
| **7. Send** | | Never sends anything by itself | Sends it |
| **8. Close** | | Keeps the result with everything that led to it | Won or lost, and why |

Questions to the customer are normal. The answers are one more document, and stations 2 and 3 run again.

## The model never overwrites a person

![The model writes text A, a person changes it to B. When the model runs again and writes C, B stays on the page and C waits next to it, until somebody accepts or dismisses it](../diagrams/documents-proposal.png)

This is the most important rule here, and it is small: [`Section.cs`](../../ai/dotnet/AiParts/Section.cs). A text knows if a person wrote
it. If so, a new text of the model waits as a proposal. Every section has a version number, so two people who save at the same time
notice it as well.

## A questionnaire with 200 questions

![Find the questions in the file, search only in approved documents, draft an answer with its source or mark it as open, let a person read each one, and fill in the same file](../diagrams/documents-answers.png)

- **No source, no answer.** The model may say "needs an answer". This is a good result, and has its own colour on the screen. A
  certificate that you do not have, written into an offer, is much worse than an empty cell.
- **Only documents that are approved for customers** are searched here. That is a tick on the document, set by a person, and the
  [check in the database](rag.md#who-may-see-what) looks at it for every hit.
- **Fill in the file of the customer**, cell by cell, and change nothing else in it. They compare ten offers and want theirs back.
- **Answers that were approved** are the best source for the next time. Save them with the date, and look at them once a year.

## Slides, PDF, letter

The model writes text for the places of a template. The program puts it in. The model never designs a slide, and never writes the code
that does. So everything looks like your company, and a text that is too long is an error that the program finds.

## What belongs to every station

- **It can run again**, and gives the same result or a proposal. Somebody will press the button twice.
- **It is a [job](model-calls.md#longer-than-a-few-seconds-a-job)** when it takes more than a few seconds.
- **It leaves a trace**: who, when, which version of the prompt, which documents, how often a person changed the result.
- **It can be switched off**, and then a person does this step by hand in the same place.

## Build it in this order

1. The stations with **no model at all**: upload, sections to fill in by hand, votes, files, history. This is already useful, and it shows
   if the order of the steps is right.
2. The card. It saves the most time and is easy to check.
3. The search in your documents, then the questionnaire.
4. Slides and letters last. They look impressive in a demonstration, and save the least.
