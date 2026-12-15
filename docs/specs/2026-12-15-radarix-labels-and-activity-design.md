# Radarix: labels in the list, and activity in the sidebar. Design

Status: the owner said "dann mal los" to both proposals, 2026-12-15.

## Intent

The owner wants to handle issues and pull requests from Radarix instead of
switching to GitHub for every reply:

- see what happened on an item (comments and events) in the detail column;
- read the comments and answer them;
- close and reopen;
- see labels in the list and filter by them.

## Where things are today

- **The detail column.** `App/Main/ItemDetail.swift` is shown in the third
  column (`SidebarLayout`) or in the inspector (`GroupedListLayout`). It shows
  status, author, labels, assignees, reviewers and the update time, plus "Open
  in window" / "Show description", "Open on GitHub" and "Assign to me".
  - When `descriptionPlacement == .sidebar`, it adds the rendered description
    (`DescriptionContent`) in a web view with a fixed height of 360 pt.
- **The description.** GitHub renders it to HTML (`renderedBody`).
  `DescriptionPage` wraps it in a page with a strict content policy and a
  navigation rule: only our own page loads, and a clicked link opens in the
  browser.
- **The timeline** (`/issues/{n}/timeline`) is already fetched, but only for
  `hasOtherActivity`. Nothing of it is shown.
- **Writes.** `setAssigned` already writes through `GitHubClient.send`. 403/404
  becomes `AssignError.notPermitted`, which has a message. The OAuth sign-in
  has the `repo` scope. A personal access token may lack write access.
- **Labels.** Every `Item` stores `labels: [Label]` (a name and a hex color).
  The list rows (`ItemRow`) do not show them. The menu bar popover has its own
  row (`MenuBarItemRow`).
- **Filters.** `FilterSet` has fixed flags in three groups: attention,
  assignment and kind. Flags in a group are ORed, and groups are ANDed. It is
  stored in `Settings.filter` and decoded tolerantly.

## Part A: labels in the list and as a filter

**Rows.** In the main window, an item's labels show as small tinted capsules
on the caption line (repository, number, time).

- At most three show; any more become "+N". The order is GitHub's.
- They reuse the look of the detail column's `LabelList` (move it to a shared
  place).
- The menu bar popover is unchanged.

**Filter.**
- **The button.** The filter bar gets a "Labels" menu button after
  "Issues", with its own separator.
- **The menu** lists every label name that occurs on the items the other
  filters leave, plus every selected label (so it can always be cleared).
  Each entry has a color dot and a checkmark when selected.
- **Names.** Names are compared case-insensitively. The same name in two
  repositories is one entry; its color is the first one found. The list is
  sorted alphabetically.
- **Matching.** Selecting several labels ORs them: an item matches if it has
  any one of them. No selection means no constraint. The labels group is
  ANDed with the other groups, like every other group.
- **The button title** shows the state:
  - no selection: "Labels";
  - one or two labels: their names, comma-separated;
  - more: "N labels".
  - The menu ends with "Show all", which clears the selection.
- **Persistence.** The selection is part of `FilterSet` (for example
  `labels: Set<String>`, stored lowercased), so it survives a relaunch.
  Decoding stays tolerant: a file without the key decodes as no selection.
- **Unaffected.** Counts, badges and notifications ignore filters today and
  keep doing so.

## Part B: activity, comments and close/reopen in the detail column

**What the user sees.**
1. **The top.** The fields and buttons from today stay at the top of the
   detail column.
2. **"Activity"** comes below them: one web view in GitHub's order, oldest
   first.
   - When the description is shown inline, it comes first, as the opening
     post. The description window is unchanged.
   - **Comments** show avatar, login, relative time and the rendered body.
   - **Reviews** (pull requests) show their state, for example "carol
     approved", "changes requested" or "commented", with the review's body if
     it has one.
   - **Events** are one short line each: labeled/unlabeled (with the label),
     assigned/unassigned, closed (with its reason when GitHub sends one;
     often it sends none), reopened, merged, renamed, review
     requested/removed, marked ready / converted to draft, locked and
     unlocked.
     - **cross-referenced:** links to the referencing issue or pull request
       (`source.issue`).
     - **referenced:** names a commit. "referenced in commit abc1234" links
       to `https://github.com/<owner>/<repo>/commit/<sha>`, built from
       `commit_id`. `commit_url` is an API URL and is not used.
   - **Not shown:** commits and force pushes are summed up as one line per
     run, such as "pushed 3 commits". Other event types are left out.
   - **Review comments** on lines of code are not shown. Each
     `line-commented` entry becomes one line, "commented on code (N)", with a
     link to the item on GitHub. This is independent of the review it
     belongs to, since the two can land on different pages. *(My call.)*
3. **Length.** The unit is raw timeline entries.
   - The newest page of up to 100 entries loads first. "Load older" loads the
     page before it.
   - A page can show fewer rows, because some entries are hidden or folded.
     That is accepted.
   - A run of commits split across two pages shows as two lines. *(My call.)*
4. **The reply box** is pinned at the bottom of the column. It is a
   multi-line text field for Markdown, with:
   - "Comment" (⌘↩), enabled when the text is not blank;
   - "Close" on an open item, or "Reopen" on a closed issue or a closed,
     unmerged pull request. A merged pull request has neither. Closing an
     issue offers "Close as completed" and "Close as not planned".
     *(Reopening pull requests is my call.)*
   - While a request runs, the buttons are disabled and a progress indicator
     shows.
   - **On success:** the text is cleared and the activity reloads.
   - **On failure:** the text stays, and the error shows under the box in the
     same style as `AssignButton`'s.
5. **Write failures.** No pre-check of permissions.
   - A 403 or 404 from a write shows "Your sign-in may not comment on or
     change this item." (one new string). A locked conversation shows the
     same message.
   - A 422, for example a reopen GitHub refuses because the pull request's
     branch is gone, shows "GitHub refused this change." (one new string).
6. **Layout.** The activity web view takes the space between the top and the
   reply box. No fixed 360 pt height and no nested scrolling for it.
   - The inline description's own fixed-height view goes away, because the
     description is now part of the activity page.

**Rules.**
- **Security.** The activity page uses the same content policy and navigation
  rule as `DescriptionPage`. Every link opens in the browser, and nothing
  else loads. All GitHub-supplied text (logins, label names, titles) is
  HTML-escaped. Comment bodies are GitHub's `body_html`.
- **Owner.** Every request goes through `RadarixController.owner(of:)`, as
  for the description and "Assign to me". That includes its fallback to the
  first session that has the repo's state.
  - When it finds no session, the activity shows "Not signed in to an
    account that watches this repository." (the existing Insights string),
    and the reply box is hidden.
  - `DescriptionError.noOwner` gets the same message in
    `AppModel.message(for:)`.
  - *(My call: follow `setAssigned`.)*
- **Attention.** An item the user has answered must not come back as
  "updated" with their own reply counted. The sync already ignores the
  viewer's own activity (`ActivityProbe`). That is not enough: the item's
  seen mark is the stored `updatedAt`. The user may answer a comment the
  sync has not fetched yet. That comment would later mark the item updated,
  and the reply would count in "N new comments".
  - **The rule:** after a successful comment, close or reopen, the item is
    marked seen as of GitHub's answer. Use the item's `updated_at` from the
    answer (for a comment, take the item from a follow-up GET or the
    answer's timestamp). Use its comment count where available.
  - **Syncs:** the mark must survive a sync that is running at that moment,
    in the same way other seen marks do.
  - *(My call.)*
- **After Close or Reopen,** the item's status is updated locally from
  GitHub's answer, without waiting for the next sync.
  - The selected row stays in the list until the selection changes: the
    existing pin in `MainWindow.visibleEntries` already keeps it.
  - The detail column shows "Reopen".
- **Endpoints.** Issues are closed and reopened with `PATCH
  /repos/{o}/{r}/issues/{n}` (`state`, `state_reason`). Pull requests use
  `PATCH /repos/{o}/{r}/pulls/{n}` (`state`), the documented way. A merge
  from Radarix is out of scope.
- **Loading.** Activity loads when an item is selected, and again after
  every own write and after "Try again". It is not cached on disk.
  Switching items cancels the load in flight, as `DescriptionContent` does.

## Non-goals

- Editing or deleting comments, reactions, editing labels, assignees,
  milestones or the title, merging, and review comments on code.
- Live updates of the activity while it is open (it reloads on selection and
  after writes).
- A label filter in the menu bar popover.
- Installing updates from inside the app.

## Anti-goals

The design has failed if:

- a comment's HTML can run script, load a frame or navigate the web view;
- a write goes out with an account other than the one Radarix uses for that
  repo everywhere else (`owner(of:)`);
- a typed reply is lost because a request failed;
- an item the user just answered shows up as "updated" because of that
  answer.

## Approaches

1. **Our choice: one web view for the activity, native controls around it.**
   - It reuses GitHub's rendering (code, tables, images) and
     `DescriptionPage`'s protection.
   - One scrolling surface.
2. **Native SwiftUI rows with Markdown turned into AttributedString.**
   - Against it: it loses GitHub's rendering of tables, images, mentions and
     task lists, and it is much more code.
3. **One web view per comment.**
   - Against it: too heavy for long threads, and the scrolling nests.

## Left to the builder

- **Names:** the types, views and the activity page's HTML and CSS. The page
  should match the description's styles.
- **Which endpoint:** timeline with `application/vnd.github.html+json`, or
  comments and events separately. Pick from GitHub's docs. The result must be
  the list above. GitHub's timeline page does not name the HTML media type,
  although its schemas have `body_html`. Check this with a recorded response
  or a fixture from the docs, and fall back to `body` as plain escaped text
  when `body_html` is missing.
- **How "Load older" pages:** for example, last page first using the
  existing `getLastPage` pattern.
- **Strings:** the English strings and their entries in
  `Localizable.xcstrings`, translated like the existing ones.
