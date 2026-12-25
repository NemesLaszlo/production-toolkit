namespace AiParts;

/// <summary>
/// Points that a model gives can be useless in ways that no error shows. Give it all points of one run together, log the
/// doubts, and watch how often they come. A text that gave orders to the model looks like this too.
/// </summary>
public static class ScoreCheck
{
    public static IReadOnlyList<string> Doubts(IReadOnlyCollection<(int Points, string Reason)> scores)
    {
        if (scores.Count < 5) return [];
        var doubts = new List<string>();
        if (scores.GroupBy(score => score.Points).Max(group => group.Count()) > scores.Count * 0.8)
            doubts.Add("More than 80 percent have the same points.");
        if (scores.Average(score => score.Points) > 90)
            doubts.Add("The average is above 90, so the points do not tell anybody apart.");
        if (scores.Select(score => score.Reason.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).Count() == 1)
            doubts.Add("Every reason is the same.");
        return doubts;
    }
}
