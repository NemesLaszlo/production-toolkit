namespace AiParts;

/// <summary>
/// A text that a model and a person both write. What a person has written is never replaced by a model: its new text waits
/// as a proposal until somebody accepts it. Save it with a version number, so that two people do not overwrite each other.
/// </summary>
public sealed record Section(string Text = "", bool WrittenByPerson = false, string? Proposal = null)
{
    /// <summary>An empty answer changes nothing. A model that has nothing to say does not delete what is there.</summary>
    public Section FromModel(string text) =>
        string.IsNullOrWhiteSpace(text) ? this : !WrittenByPerson ? new Section(text) : this with { Proposal = text == Text ? null : text };

    public Section FromPerson(string text) => new(text, true, Proposal == text ? null : Proposal);

    /// <summary>An accepted text counts as written by a person: somebody has read it and answers for it.</summary>
    public Section Accept() => Proposal is null ? this : new Section(Proposal, true);

    public Section Dismiss() => this with { Proposal = null };
}
