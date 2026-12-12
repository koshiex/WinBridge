using System.Windows.Automation;

namespace WinBridge.Guest;

internal sealed class Automation
{
    // Never accumulate worker threads if a third-party UI Automation provider stops responding.
    private Task<object>? current;

    public object Perform(DesktopAction action)
    {
        if (current is { IsCompleted: false })
            throw new GuestError("ui_busy", "Still waiting for a previous UI Automation provider.");
        var timeout = action is DesktopAction.Select s ? s.TimeoutMs : 15_000;
        using var deadline = new CancellationTokenSource(timeout);
        var token = deadline.Token;
        current = Task.Run(() => action switch
        {
            DesktopAction.Tree tree => Tree(tree, token),
            DesktopAction.Select selector => Select(selector, token),
            _ => throw GuestError.Invalid("Unsupported automation operation.")
        });
        try { return current.WaitAsync(token).GetAwaiter().GetResult(); }
        catch (OperationCanceledException)
        {
            throw new GuestError("timeout", "UI Automation exceeded its time limit.");
        }
        finally
        {
            if (current.IsCompleted)
                current = null;
        }
    }

    private static object Tree(DesktopAction.Tree options, CancellationToken token)
    {
        var nodes = new List<object>();
        var pending = new Queue<(AutomationElement element, int? parent, int depth)>();
        pending.Enqueue((AutomationElement.RootElement, null, 0));
        var walker = TreeWalker.ControlViewWalker;
        bool truncated = false;
        while (pending.TryDequeue(out var item))
        {
            token.ThrowIfCancellationRequested();
            try
            {
                int index = nodes.Count;
                nodes.Add(new { item.parent, item.depth, element = Describe(item.element) });
                if (item.depth >= options.Depth)
                    continue;
                var child = walker.GetFirstChild(item.element);
                while (child != null)
                {
                    token.ThrowIfCancellationRequested();
                    if (nodes.Count + pending.Count >= options.Limit)
                    {
                        truncated = true;
                        break;
                    }
                    pending.Enqueue((child, index, item.depth + 1));
                    child = walker.GetNextSibling(child);
                }
            }
            catch (ElementNotAvailableException) { /* Window closed while enumerating. */ }
        }
        return new { nodes, truncated };
    }

    private static object Select(DesktopAction.Select request, CancellationToken token)
    {
        var conditions = new List<Condition>();
        if (request.Name != null)
            conditions.Add(new PropertyCondition(AutomationElement.NameProperty, request.Name));
        if (request.AutomationId != null)
            conditions.Add(new PropertyCondition(AutomationElement.AutomationIdProperty, request.AutomationId));
        var condition = conditions.Count == 1 ? conditions[0] : new AndCondition(conditions.ToArray());

        while (true)
        {
            token.ThrowIfCancellationRequested();
            WindowsDesktop.CheckDesktop();
            var match = Find(condition, token);
            if (match != null)
            {
                var description = Describe(match);
                switch (request.Op)
                {
                    case "ui.invoke":
                        if (!match.TryGetCurrentPattern(InvokePattern.Pattern, out var invoke))
                            throw new GuestError("pattern_unavailable", "Element does not support Invoke.");
                        token.ThrowIfCancellationRequested();
                        ((InvokePattern)invoke).Invoke();
                        break;
                    case "ui.set":
                        if (match.Current.IsPassword)
                            throw new GuestError("access_denied", "Cannot set a password element.");
                        if (!match.TryGetCurrentPattern(ValuePattern.Pattern, out var value) ||
                            ((ValuePattern)value).Current.IsReadOnly)
                            throw new GuestError("pattern_unavailable", "Element does not accept Value.");
                        token.ThrowIfCancellationRequested();
                        ((ValuePattern)value).SetValue(request.Value!);
                        break;
                }
                return new { element = description };
            }
            if (request.Op != "ui.wait")
                throw new GuestError("not_found", "Element not found.");
            Task.Delay(120, token).GetAwaiter().GetResult();
        }
    }

    private static AutomationElement? Find(Condition condition, CancellationToken token)
    {
        // Search each top-level window separately. Do not recursively walk the whole desktop.
        AutomationElement? found = null;
        foreach (AutomationElement window in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
        {
            token.ThrowIfCancellationRequested();
            try
            {
                foreach (AutomationElement element in window.FindAll(TreeScope.Subtree, condition))
                {
                    if (found != null)
                        throw new GuestError("ambiguous_element", "Multiple matches. Use both name and automationId.");
                    found = element;
                }
            }
            catch (ElementNotAvailableException) { /* Skip transient windows. */ }
        }
        return found;
    }

    private static object Describe(AutomationElement element)
    {
        var current = element.Current;
        var rect = current.BoundingRectangle;
        var bounds = rect.IsEmpty || !double.IsFinite(rect.X + rect.Y + rect.Width + rect.Height)
            ? null : new { x = rect.X, y = rect.Y, width = rect.Width, height = rect.Height };
        return new
        {
            name = current.IsPassword ? "" : current.Name,
            automationId = current.AutomationId,
            controlType = current.ControlType.ProgrammaticName,
            processId = current.ProcessId,
            enabled = current.IsEnabled,
            offscreen = current.IsOffscreen,
            bounds
        };
    }
}
