# Matching

Many features ask the same question: which entries of a long list belong to this text? Skills in a CV, products in a mail, a cost
centre for an invoice, people for a project. The list is too long for a prompt, and a model that does not see it invents entries that
sound right.

## Entries of a catalogue

![Every entry of the catalogue gets a vector once. For each text the 200 nearest entries go to the model. Its choice counts when the id was on the list, or when its name is near a real entry. Everything else is left out](../diagrams/matching-catalogue.png)

```csharp
public sealed record Choice(Suggestion[] Items); // each with an id and a name

var nearest = await catalogue.ShortlistAsync(text, count: 200, cancel);
var (list, shown) = Catalogue.ToPrompt(nearest, maxLength: 20_000);
var answer = await ModelCall.AskAsync<Choice>(model, "skills-v4", system,
    data: list + "\n" + PromptText.Fence("text", text, maxLength: 20_000), CallBudget.Job, cancel: cancel);
var entries = await catalogue.ResolveAsync(answer.Items, shown, cancel: cancel); // null for each one that was left out
```

**The model suggests, the program decides which entry that is** ([`Catalogue.cs`](../../ai/dotnet/AiParts/Catalogue.cs)):

- An id counts only when it was on the list that the model got. An id that exists and was not shown is a guess.
  `ToPrompt` drops whole entries when the list gets too long, and `shown` has only those that are left.
- Otherwise the name is compared with all entries. Near enough is an entry, everything else is left out. 0.6 is a starting value.
  Try it with a hundred real names, and look at those just above and just below.
- **Nothing is created automatically.** Names that were left out are worth a list: if one comes up every week, the catalogue has a gap,
  and a person adds the entry.

**You need no database for vectors.** Some ten thousand of them fit into the memory of the application, and a search takes
milliseconds ([`VectorIndex.cs`](../../ai/dotnet/AiParts/VectorIndex.cs)). Save them in the database that you have. An own service is
worth it with millions of entries, or when many applications share them.

**When the vectors are not available**, the short list has the entries whose whole name is in the text, and only ids and equal names count in the answer. It gets worse,
and nothing breaks. Log the error that `onProblem` gets. Otherwise nobody notices that it has been worse for a month.

## People for a task

![A formula gives points to everybody. The best 25 go to the model without names. It gives reasons and points, and a person decides. If the model fails, the order of the formula is still there](../diagrams/matching-people.png)

1. **A formula first.** For example 2 points for each skill that is needed, 1 for each that would be nice, times a factor for the
   level. Everybody gets a number, always the same one, and it can be explained.
2. **The best 25 go to the model.** Keep some of the 25 places for people who get no points and have long experience: the formula knows
   only what is in the catalogue. The model reads the rest: similar work, a project of the same kind. It returns points **and a reason** for
   each person.
3. **One call for all of them, if they fit.** Points from two calls are hard to compare. If you need groups, give each one the same scale
   with examples, mark a group that fails, and count the others. The formula still has an order for everybody.
4. **Check the answer:** only people who were in this call, each one once, points between 0 and 100.
5. **Do not show the model its last answer.** It would repeat it. If you want a second opinion, ask as if it was the first time.
6. **A person decides**, and sees both numbers and the reason.

**Look for scores that say nothing.** Models like to give everybody 85. [`ScoreCheck.cs`](../../ai/dotnet/AiParts/ScoreCheck.cs) notices
when most points are the same, all are very high, or every reason is identical. Give it the points of everybody together. It
returns sentences: write them to the log. The user still gets the result, and you learn that the prompt needs work, or that a CV has given orders to the
model.

## When it is about people

Choosing people with AI has rules of its own. In the EU, software that filters or ranks applicants, or decides about the work of
employees, is mostly **high risk** under the AI Act. Talk to a lawyer before you build it, not before you release it. What helps in any case:

- Names, photos, age, gender, nationality and family do not go into the prompt. They change the result, and nobody can say how.
- The list is a proposal. Nobody is refused by a program.
- Each person can see why they were or were not proposed, and correct their data.
- Compare groups from time to time: are some people never proposed?
