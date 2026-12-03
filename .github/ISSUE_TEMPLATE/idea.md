---
name: Idea / needs spec
about: A ticket filed before it is specified. It can't start until its spec is written and approved (Docs/workflow.md, "Specs and tests").
title: "<type>(<scope>): <summary>"
labels: ticket, needs-spec
---
Epic: #<n>

<!-- Ideas only. Keep the first line as it is: `Epic: #<n>` names the epic the idea belongs to.
     File it with `tools/ticket.sh file --idea ...`: that adds the `ticket`, `type: <type>` and `needs-spec` labels.
     An idea is Backlog or stretch, never a committed sprint ticket: it has no estimate. -->

## Goal
One or two sentences: what would be different, and why it matters.

## Context
What is known so far, and where it was noticed. Links to the decisions or documents involved.

## Open questions
What has to be decided or found out before the criteria can be written.

The spec is written and approved before the work starts: the body is rewritten into the ticket template (`ticket.md`), the issue keeps its number, and the `needs-spec` label is removed.
