# Quality

"I tried it and it looks good" is how most AI features are tested. Then somebody changes one sentence in a prompt, three things get
better, and the one that a customer needs is broken. The answer is the same as for other code: tests that run after every change.

![A change of the prompt, the model or the search runs against test questions. If it is good enough it is released, with its version. In production the numbers are watched, and a bad answer becomes a new test question](../diagrams/ai-quality.png)

## Test questions

Twenty real cases are enough to start, and better than two hundred that somebody made up. For each one write down what must be in
the result, and what must not.

| What | How to check | When |
|---|---|---|
| Everything around the model: limits, ids, quotes, errors | Normal tests with a fake model. [Ours](../../ai/dotnet/AiParts.Tests) take three seconds. | Every commit |
| Has somebody changed a prompt without a new number? | A test with a hash of each prompt. It fails until the number is changed too. | Every commit |
| Does the search find the right document? | [`search.py measure`](../../ai/search/search.py) with your questions | After a change of the index, and every night |
| Is the answer right? | The real model with your cases. Check facts with code: this date, this entry, no more than five points. | After a change of the prompt or the model |
| Does it read well? | A person reads ten of them | Before a release |

`search.py measure` counts how often one of the right documents is among the first five, and fails below 80 percent:

```bash
python ai/search/search.py measure questions.json --goal 0.8
```

**Look at the search first.** When an answer is wrong, mostly the right document was not found, and no prompt can repair that.

**A model that judges another model** can sort a thousand answers for you. It is no gate. It likes long texts, and texts that sound like its
own. Compare its judgement with that of a person on fifty cases before you believe it.

A model gives different answers to the same question. So do not compare the text, run important cases three times, and set a goal
such as 8 of 10. Some cases must always work. They have no percentage.

## Versions

- The prompt is a file in the repository, with a number: `summary-v3`. It is reviewed like code.
- The version of the prompt and the name of the model are saved **with every result**. Otherwise nobody can say later which answers have
  to be made again.
- A model has a fixed version, and not "latest". Providers switch old ones off: put the date into your calendar, and run the tests with
  the next one a month earlier.

## In production

| Number | What it tells you |
|---|---|
| Quotes that were found, of all quotes | Goes down: the model invents more, or the documents got worse |
| Results that a person changed before accepting them | The best number of all. What did they change? |
| Proposals that were dismissed | The step is not useful in this form |
| Names that were not in the catalogue | The catalogue has gaps, or the prompt is wrong |
| Refusals, answers that were cut off, attempts | Limits are too small, or the service has a bad day |
| Tokens and time for each step | Your bill, and the patience of your users |

`ModelCall` gives you the last two rows with each call. Put an alert on the cost, because a mistake in a loop is expensive in one night.

Give people a button for "this is wrong", with one line for the reason. Each click is a test question for free.
