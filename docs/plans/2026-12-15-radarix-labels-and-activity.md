# Labels in the list and activity in the sidebar: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Two additions to Radarix's main window.
- The list shows labels and can filter by them.
- The detail column shows an item's activity. The user can comment on,
  close and reopen the item there.

**Architecture:**
- **In `RadarixKit`, pure functions do the parts that can break quietly:**
  label choices and matching, turning the timeline into display entries,
  rendering the activity HTML, and the seen mark after one's own write.
- **`GitHubClient`** gets one read (a timeline page) and two writes (comment,
  state).
- **`RadarixController`** routes all three through `owner(of:)`, like
  `setAssigned`.
- **The app** adds the label chips and the filter menu, the activity web view
  (reusing `DescriptionWebView` and `DescriptionPage`'s policy) and a reply
  box.

**Tech Stack:**
- Swift 6 (strict concurrency), SwiftUI, WebKit;
- the `RadarixKit` Swift package, Swift Testing;
- XcodeGen (`project.yml`).

**Spec:** `docs/specs/2026-12-15-radarix-labels-and-activity-design.md`

## Global Constraints

- **Toolchain:**
  - macOS 15, Swift 6 strict concurrency, no new warnings;
  - it must build on Xcode 26.6 / Swift 6.3 (CI) and on Xcode 27.
- **Code:** no method references as Binding setters.
- **Strings:**
  - every new UI string is English in code and gets `de`, `fr` and `pl`
    entries in `App/Resources/Localizable.xcstrings`, in the style of the
    existing translations;
  - exact strings fixed by the spec:
    - "Your sign-in may not comment on or change this item."
    - "GitHub refused this change."
    - "Not signed in to an account that watches this repository." (existing,
      reused)
    - "Labels"
    - "Show all"
    - "Load older"
    - "Comment"
    - "Close"
    - "Close as completed"
    - "Close as not planned"
    - "Reopen"
- **Security:**
  - the activity page uses `DescriptionPage`'s content policy and navigation
    rule unchanged: no script, frame, form target or `<base>`, and every link
    opens in the browser;
  - every GitHub-supplied string except `body_html` is HTML-escaped.
- **Writes** go out only through the session `RadarixController.owner(of:)`
  returns.
- **Language:** code, comments and commits are in English.
- **Commits:**
  - Conventional Commits;
  - footer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`;
  - commit on branch `feat/labels-and-activity` only, never push.
- **Never:**
  - launch the app;
  - read or change the keychain items `dev.noix.radarix.credential(.debug)`;
  - send real GitHub requests.
- **Tests:** `cd Packages/RadarixKit && swift test`, all green.
- **Build:**
  1. `xcodegen generate`;
  2. `xcodebuild -scheme Radarix -configuration Debug build`, which must end
     in `BUILD SUCCEEDED` with no new warnings.

## Review Focus

1. **A comment body with `<script>`, `<iframe>`, `onerror=`, or a login or
   label name with `<b>` or `"`.** The page shows text, runs nothing and
   keeps its policy. (Task 3)
2. **A reply fails (offline, 403, 422).** The typed text stays in the box and
   the right message shows. (Task 5, by construction. Task 4 tests the error
   mapping.)
3. **The user comments on an item the sync has not refreshed, while a sync
   pass runs.** After the pass, the item is seen and `newComments == 0`.
   (Task 4)
4. **A label selection that no listed item has any more.** It is still in the
   menu so it can be cleared, and the list is empty rather than unfiltered.
   (Task 1)
5. **A timeline page with only hidden event types, or a run of 120 commits.**
   No crash or empty-page glitch: it shows nothing, or one "pushed 120
   commits" line. (Task 2)

---

### Task 1: Labels in the rows and as a filter

**Files:**
- Modify: `Packages/RadarixKit/Sources/RadarixKit/Filtering/ItemFilter.swift`
- Create: `App/Main/LabelChips.swift`. Move `LabelList` and `Color(hex:)` out
  of `ItemDetail.swift` into it.
- Modify: `App/Main/ItemDetail.swift`
- Modify: `App/Main/ItemRow.swift`
- Modify: `App/Main/FilterBar.swift`
- Modify: `App/Main/MainWindow.swift`
- Modify: `App/Main/SidebarLayout.swift` (previews)
- Modify: `App/Resources/Localizable.xcstrings`
- Test: `Packages/RadarixKit/Tests/RadarixKitTests/ItemFilterTests.swift`

**Interfaces:**
- Produces:
  - `FilterSet.labels: Set<String>`. These are lowercased names, coded under
    the key `labels`, and a missing key decodes as `[]`.
  - `FilterSet.matches(...)` gets a new last parameter,
    `labelNames: [String]`. The labels group is satisfied when `labels` is
    empty or any lowercased name is in `labels`.
  - `public struct LabelChoice: Sendable, Equatable, Identifiable { public let key: String; public let name: String; public let colorHex: String? }`.
    `key` is lowercased and is the `id`. `name` and `colorHex` come from the
    first label found.
  - `ItemFilter.labelChoices(_ records: [ItemRecord], filter: FilterSet, viewers: ViewerLogins, scope: BotScope) -> [LabelChoice]`:
    - the labels on the records `visible(...)` returns with
      `filter.labels` cleared;
    - plus every key in `filter.labels` not among them, with `name = key`
      and `colorHex = nil`;
    - sorted by `name`, case-insensitively.
  - App: `LabelChips(labels: [Label], limit: Int?)`. With a `limit`, it shows
    at most that many chips and then a "+N" text.

- [ ] **Step 1: Write the failing tests in `ItemFilterTests`:**
  - `labelFilterMatchesAnySelectedLabelCaseInsensitively`:
    - items with labels `["Bug"]`, `["ui"]` and `[]`;
    - `filter.labels = ["bug", "docs"]`;
    - `visible` returns only the first.
  - `emptyLabelSelectionDoesNotFilter`: all three are visible.
  - `labelChoicesMergeNamesAcrossReposAndKeepFirstColor`:
    - repo A has `Bug`/`ff0000`, repo B has `bug`/`00ff00` and `ui`;
    - the choices are `[("bug", "Bug", "ff0000"), ("ui", "ui", _)]`.
  - `labelChoicesKeepSelectedLabelsThatNoItemHas` (Review Focus 4):
    - `filter.labels = ["gone"]`, and no item has it;
    - the choices contain `LabelChoice(key: "gone", name: "gone", colorHex: nil)`;
    - `visible` is empty.
  - `labelChoicesIgnoreTheLabelSelectionButHonourOtherFilters`: an item that
    the kind filter removes contributes no choice.
  - `filterSetWithoutLabelsKeyDecodesEmpty`: decoding the JSON
    `{"new":true}` gives `labels == []`.
- [ ] **Step 2:** Run `swift test --filter ItemFilterTests`. It must FAIL.
- [ ] **Step 3: Implement the Kit part.**
- [ ] **Step 4: Implement the App part.**
  - **Rows.** `ItemRow` shows `LabelChips(labels: item.labels, limit: 3)` at
    the end of its caption `HStack`, only when there are labels.
  - **Detail column.** `ItemDetail` uses `LabelChips(labels:limit: nil)`.
  - **Filter bar.** `FilterBar` takes `labelChoices: [LabelChoice]` and
    shows, after "Issues" and a separator, a `Menu` built from
    `Toggle`s with color dots:
    - the menu ends with a divider and "Show all", which clears
      `filter.labels`;
    - the button title is "Labels" with no selection, the names joined with
      ", " for one or two, and "%lld labels" for more.
  - **Main window.** `MainWindow` computes the choices with
    `ItemFilter.labelChoices` from the same records and scope as the list.
  - **Strings.** Add "Labels", "Show all", "%lld labels" and "+%lld" in four
    languages.
- [ ] **Step 5: Run the checks.**
  - `swift test` must PASS.
  - The Debug build must succeed with no warnings.
- [ ] **Step 6:** Commit `feat: show labels in the list and filter by them`.

### Task 2: Read an item's timeline as activity entries

**Files:**
- Create: `Packages/RadarixKit/Sources/RadarixKit/Activity/ActivityEntry.swift` (the model and `ActivityTimeline.entries(from:)`)
- Modify: `Packages/RadarixKit/Sources/RadarixKit/GitHub/APIModels.swift`. Add a fuller
  `TimelineItemDTO`; leave `TimelineEntryDTO` alone.
- Modify: `Packages/RadarixKit/Sources/RadarixKit/GitHub/GitHubAPI.swift`
- Modify: `Packages/RadarixKit/Sources/RadarixKit/GitHub/GitHubClient.swift`. Add a page
  fetch that returns the `Link` relations.
- Modify: `Packages/RadarixKit/Sources/RadarixKit/Controller/AccountSession.swift`. Add a
  pass-through, and the needs-reauth stub API.
- Modify: `Packages/RadarixKit/Sources/RadarixKit/Controller/RadarixController.swift`
- Create: `Packages/RadarixKit/Tests/RadarixKitTests/Fixtures/timeline-activity.json`.
  Write it from GitHub's documented timeline event shapes. It covers:
  - `commented` with `body_html`;
  - `reviewed` with `state` `approved`;
  - `line-commented` with 2 `comments`;
  - `labeled` with `label`;
  - `closed` without `state_reason`;
  - `cross-referenced` with `source.issue`;
  - `referenced` with `commit_id`;
  - 3 `committed`, then 1 `head_ref_force_pushed`;
  - `subscribed`, which is hidden.
- Test: `Packages/RadarixKit/Tests/RadarixKitTests/ActivityTimelineTests.swift`
- Test: `Packages/RadarixKit/Tests/RadarixKitTests/GitHubAPITests.swift`
- Test support: `Packages/RadarixKit/Tests/RadarixKitTests/Support/StubGitHubAPI.swift`

**Interfaces:**
- Produces, in `ActivityEntry.swift`:

  ```swift
  public struct ActivityEntry: Sendable, Equatable, Identifiable {
      public let id: String          // GitHub's node/event id, or "commits-<first sha>"
      public let date: Date?
      public let actor: String?      // login
      public let avatarURL: URL?
      public let kind: Kind
      public enum Kind: Sendable, Equatable {
          case comment(html: String?, text: String?)
          case review(state: String, html: String?, text: String?)   // state lowercased: approved, changes_requested, commented, dismissed
          case codeComments(count: Int)
          case commits(count: Int)                                   // folded run of committed + head_ref_force_pushed
          case labeled(name: String, colorHex: String?), unlabeled(name: String, colorHex: String?)
          case assigned(login: String), unassigned(login: String)
          case closed(reason: String?), reopened, merged
          case renamed(from: String, to: String)
          case reviewRequested(login: String), reviewRequestRemoved(login: String)
          case crossReferenced(title: String, number: Int, url: URL)
          case referencedCommit(sha: String, url: URL)
          case readyForReview, convertedToDraft, locked, unlocked
      }
  }
  public struct ActivityPage: Sendable, Equatable {
      public let entries: [ActivityEntry]
      public let olderPage: Int?    // page number for "Load older"; nil on the first page
  }
  public enum ActivityTimeline {
      static func entries(from items: [TimelineItemDTO], repo: RepoRef) -> [ActivityEntry]
  }
  ```

- Produces in `GitHubAPI`:
  - `func timelinePage(number: Int, in repo: RepoRef, page: Int?) async throws -> ActivityPage`.
    `page == nil` means the newest page, with `per_page=100` and
    `Accept: application/vnd.github.html+json`. `olderPage` comes from the
    page's `rel="prev"`. When nil was asked and there is a `rel="last"`, the
    client fetches that page; otherwise page 1 is the newest.
- Produces in `RadarixController`:
  - `func activity(of key: ItemKey, page: Int?) async throws -> ActivityPage`.
  - It throws `DescriptionError.noOwner` when `owner(of:)` has no session or
    the repo has no state.
- Produces in the stub:
  - `scriptTimelinePage(_ number: Int, page: Int?, _ results: Result<ActivityPage, GitHubError>...)`;
  - `Call.timelinePage(number:repo:page:)`.

- [ ] **Step 1: Write the failing tests:**
  - `ActivityTimelineTests.fixtureMapsToEntries`: the fixture gives exactly,
    in order:
    - comment;
    - review `approved`;
    - codeComments 2;
    - labeled;
    - closed with reason nil;
    - crossReferenced;
    - referencedCommit, with url `https://github.com/<owner>/<repo>/commit/<sha>`;
    - commits 4.
  - `subscribed` is absent.
  - `commitRunIsOneEntry` (Review Focus 5): 120 `committed` entries give one
    `.commits(count: 120)`.
  - `onlyHiddenEventsGiveNoEntries`: three `subscribed` give `[]`.
  - `commentWithoutHTMLKeepsText`: no `body_html` and `body` "a<b" give
    `.comment(html: nil, text: "a<b")`.
  - `GitHubAPITests.timelinePageAsksForHTMLAndNewestPage`, with
    `StubTransport`:
    - page 1 answers with `Link: <…page=3>; rel="last"`;
    - page 3 answers with `rel="prev"` page 2;
    - the result has `olderPage == 2`;
    - the requests asked `Accept: application/vnd.github.html+json` and
      `per_page=100`.
  - `timelinePageOnASinglePageHasNoOlderPage`.
  - `controllerActivityWithoutOwnerThrowsNoOwner`.
- [ ] **Step 2:** Run `swift test`. The new tests must FAIL.
- [ ] **Step 3: Implement.** Event names and fields follow GitHub's
  "Timeline events" docs. An unknown event is dropped.
- [ ] **Step 4:** Run `swift test`. Everything must PASS.
- [ ] **Step 5:** Commit `feat: read an item's timeline as activity`.

### Task 3: Render the activity page

**Files:**
- Create: `Packages/RadarixKit/Sources/RadarixKit/Description/ActivityPageRenderer.swift`
- Modify: `Packages/RadarixKit/Sources/RadarixKit/Description/DescriptionPage.swift`. Expose
  the policy and stylesheet to the renderer, or add an `html(body:extraCSS:)`.
  `html(body:)` and its tests stay unchanged.
- Test: `Packages/RadarixKit/Tests/RadarixKitTests/ActivityPageRendererTests.swift`

**Interfaces:**
- Consumes: `ActivityEntry` and `ActivityPage` (Task 2).
- Produces:

  ```swift
  public struct ActivityText: Sendable {
      /// One line for an entry that is not a comment or review body, e.g. "added label bug"; nil hides it.
      public var line: @Sendable (ActivityEntry.Kind) -> String?
      /// Review heading such as "approved"; the renderer prefixes the login.
      public var review: @Sendable (String) -> String
      public var date: @Sendable (Date) -> String
      public var codeCommentsLink: @Sendable (Int) -> String   // "commented on code (2)"
      public init(...)
  }
  public enum ActivityPageRenderer {
      public static func html(entries: [ActivityEntry], descriptionHTML: String?, itemURL: URL, text: ActivityText) -> String
  }
  ```

  - The App supplies `ActivityText` with localized strings.
  - The renderer owns the markup and escaping.
  - `descriptionHTML` is the opening post when not nil.
  - Label lines carry a tinted label chip.
  - `codeComments` links to `itemURL`.

- [ ] **Step 1: Write the failing tests:**
  - `escapesEverythingButBodyHTML` (Review Focus 1):
    - an actor `"<b>x</b>"`, a label `"a\"b<"` and a comment `text: "<script>"`;
    - the output contains `&lt;b&gt;x&lt;/b&gt;`, `a&quot;b&lt;` and
      `&lt;script&gt;`;
    - it contains no raw `<script>`.
  - `keepsThePolicyOfTheDescriptionPage`: the output contains the same
    `Content-Security-Policy` content as `DescriptionPage.html(body:)`.
  - `descriptionComesFirst`: the index of the description's HTML is below
    the first comment's.
  - `commitRunAndCodeCommentsRender`:
    - `.commits(3)` uses the `text.line` output;
    - `.codeComments(2)` is an `<a href>` to `itemURL`.
  - `hiddenLineIsLeftOut`: `text.line` returns nil for `.locked`, and no
    element for it is rendered.
  - `avatarUsesHTTPS`: the avatar URL appears only in an `<img src="https://…">`.
- [ ] **Step 2:** Run `swift test --filter ActivityPageRendererTests`. It must FAIL.
- [ ] **Step 3: Implement.** Use the description's look: system font, light
  and dark, comment cards with a small header row, event lines in a
  secondary color with a 1 px rail.
- [ ] **Step 4:** Run `swift test`. Everything must PASS.
- [ ] **Step 5:** Commit `feat: render an item's activity as a page`.

### Task 4: Comment, close and reopen, with the seen mark

**Files:**
- Modify: `Packages/RadarixKit/Sources/RadarixKit/GitHub/GitHubAPI.swift`
- Modify: `Packages/RadarixKit/Sources/RadarixKit/GitHub/GitHubClient.swift`, if a helper
  is needed.
- Modify: `Packages/RadarixKit/Sources/RadarixKit/Controller/AccountSession.swift`
- Modify: `Packages/RadarixKit/Sources/RadarixKit/Controller/RadarixController.swift`
- Test: `GitHubAPITests.swift`, `RadarixControllerTests.swift`, `StubGitHubAPI.swift`

**Interfaces:**
- Produces in `GitHubAPI.swift`:

  ```swift
  public enum CloseReason: String, Sendable { case completed, notPlanned = "not_planned" }
  public enum StateChange: Sendable, Equatable { case close(CloseReason?), reopen }
  public enum ItemWriteError: Error, Equatable, Sendable { case notPermitted, refused, noOwner }
  // in GitHubAPI:
  /// Posts a comment, then returns the item as GET /issues/{n} reports it.
  func comment(_ body: String, number: Int, in repo: RepoRef) async throws -> Item
  /// Issues: PATCH /issues/{n} {state, state_reason}. Pull requests: PATCH /pulls/{n} {state}.
  /// Then returns the item as GET /issues/{n} reports it.
  func setState(_ change: StateChange, number: Int, kind: ItemKind, in repo: RepoRef) async throws -> Item
  ```

  - **Errors:** a 403 or 404 on the write becomes `.notPermitted`. A 422
    becomes `.refused`. Every other error passes through.
  - **Status codes:** check how `GitHubError` carries them today. Add a case
    for 422 if it is folded into `.http(422)`, or map from `.http(422)`.
- Produces in `RadarixController`:
  - `public private(set) var writingKeys: Set<ItemKey>`.
  - `func postComment(_ body: String, on key: ItemKey) async throws` and
    `func setState(_ change: StateChange, of key: ItemKey) async throws`:
    - both throw `ItemWriteError.noOwner` without an owner;
    - both return at once, without a request, while `key` is in
      `writingKeys`.
  - After success, call `session.recordOwnWrite(_ item: Item)`, then
    `writeSnapshot()`.
- Produces in `AccountSession`:
  - a new `Mark` case `.ownWrite(ItemKey, Item)`, applied and journaled like
    the others.
  - **Apply rule.** When the stored record exists and its
    `item.updatedAt <= answer.updatedAt`:
    1. take `status`, `title`, `labels`, `assignees`, `commentCount`,
       `updatedAt` and `bodyExcerpt` from the answer;
    2. keep `isDraft` and `requestedReviewers` from the record, since
       `/issues` does not know them;
    3. mark it seen at `answer.updatedAt` with `commentsAtSeen` set to
       `answer.commentCount`.

    A newer stored record is left alone.

- [ ] **Step 1: Write the failing tests:**
  - `GitHubAPITests`:
    - `commentPostsBodyThenReadsItem`: a POST to
      `/repos/o/r/issues/7/comments` with JSON `{"body":"hi"}`, then a GET
      `/repos/o/r/issues/7`; the returned item has the GET's `comments`.
    - `closeIssueSendsStateReason`: a PATCH `/issues/7` with
      `{"state":"closed","state_reason":"not_planned"}`.
    - `reopenPullUsesPullsEndpoint`: a PATCH `/pulls/7` with
      `{"state":"open"}`.
    - `writeErrorsMap`: 403 and 404 give `.notPermitted`, and 422 gives
      `.refused`.
  - `RadarixControllerTests`:
    - `ownCommentMarksItemSeenAtAnswer`:
      - a record has `updatedAt` T0, is seen, and has `commentCount` 1;
      - the stub answers an item with T1 > T0 and `commentCount` 3;
      - after `postComment`: `attention == .seen`, `seenAt == T1`,
        `newComments == 0`.
    - `ownCommentDuringSyncSurvivesThePass` (Review Focus 3):
      - hold the items call of a running `refresh()`, then
        `postComment`, then release with the item at T0;
      - after the pass the record is still at T1 and seen.
    - The pass then sees T1, so the next sync with the item at T1 keeps it
      seen.
    - `closeUpdatesStatusLocally`: after `setState(.close(.completed))`,
      `status == .closed` and the record is seen.
    - `writeWithoutOwnerThrows`.
    - `secondWriteWhileOneRunsIsDropped`: exactly one stub call.
- [ ] **Step 2:** Run `swift test`. The new tests must FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run `swift test`. Everything must PASS.
- [ ] **Step 5:** Commit `feat: comment on, close and reopen an item`.

### Task 5: Activity and reply box in the detail column

**Files:**
- Create: `App/Main/ActivityView.swift`
- Create: `App/Main/ReplyBox.swift`
- Modify: `App/Main/ItemDetail.swift`
- Modify: `App/Description/DescriptionWebView.swift`. Add
  `scrollsToEndOnLoad: Bool = false`, which scrolls to the bottom once
  after the page finishes loading. That uses `evaluateJavaScript` from the
  native side; the page's policy still forbids page scripts.
- Modify: `App/AppModel.swift` (`message(for:)`)
- Modify: `App/Resources/Localizable.xcstrings`

**Interfaces:**
- Consumes:
  - `RadarixController.activity(of:page:)`, `renderedDescription(of:)`,
    `postComment`, `setState` and `writingKeys`;
  - `ActivityPageRenderer.html` and `ActivityText`;
  - `DescriptionPage.baseURL(for:)`.
- Produces: views only.

**Behavior:**
- **The layout of `ItemDetail`:**
  1. Today's header, field grid, buttons and `AssignButton`, in a
     `ScrollView` capped at 260 pt.
  2. `ActivityView`, filling the rest, at least 160 pt.
  3. `ReplyBox`, pinned at the bottom.
  - The inline `DescriptionContent` with its 360 pt frame goes away.
  - "Open in window" / "Show description" stays.
- **`ActivityView(key:)`:**
  - **Loading.** It loads page nil with `.task(id:)`, keyed by the item and
    a reload counter, like `DescriptionContent`. When
    `descriptionPlacement == .sidebar`, it also loads the description for
    the opening post.
  - **Display.** It renders with `ActivityPageRenderer` and shows the page
    in `DescriptionWebView` with `scrollsToEndOnLoad: true` on the first
    page.
  - **Load older.** When `olderPage != nil`, a native "Load older" button
    sits above the web view. It prepends that page's entries and
    re-renders.
  - **States.** While loading, a progress indicator shows. A failure shows
    the error with "Try again", like `DescriptionContent`.
  - **Reloads.** It reloads when `ReplyBox` reports a write. Pass a counter
    through `ItemDetail`.
- **`ReplyBox(key:onWrote:)`:**
  - **Text field.** A `TextEditor` of 3 to 8 lines for Markdown.
  - **Buttons:**
    - "Comment", with ⌘↩, enabled when the text is not blank;
    - "Close" on an open item: a `Menu` with "Close as completed" and "Close
      as not planned" for issues, and a plain button for pull requests;
    - "Reopen" on a closed issue or a closed, unmerged pull request;
    - a merged pull request shows neither.
  - **While a request runs:** everything is disabled and a progress
    indicator shows. `writingKeys` decides this.
  - **On success:** clear the text (comment only) and call `onWrote`.
  - **On failure:** the text stays (Review Focus 2), and the message shows
    in red caption below, as in `AssignButton`.
  - **No owner:** hidden when `controller.isAssignedToOwner(key) == nil`.
- **`AppModel.message(for:)`:**
  - `ItemWriteError.notPermitted` → "Your sign-in may not comment on or
    change this item."
  - `.refused` → "GitHub refused this change."
  - `.noOwner` and `DescriptionError.noOwner` → "Not signed in to an account
    that watches this repository."
- **`ActivityText` in the app:**
  - English lines such as "added label %@", "removed label %@", "assigned
    %@", "closed this", "closed this as not planned", "reopened this",
    "merged this", "changed the title from %@ to %@", "requested a review
    from %@", "mentioned this in %@ #%lld", "referenced this in commit %@",
    "pushed %lld commits", "marked this ready for review", "converted this
    to a draft", "locked the conversation" and "unlocked the conversation";
  - review states "approved", "requested changes", "reviewed" and
    "dismissed a review";
  - "commented on code (%lld)";
  - every one in four languages;
  - the date in the same relative style as `RelativeTime`.

- [ ] **Step 1: Implement.** These are views. Logic and escaping are tested in
  Tasks 1 to 4.
- [ ] **Step 2: Check the previews.** `#Preview` for `ItemDetail` with
  sample data must still compile. Add one for `ReplyBox`.
- [ ] **Step 3: Run the checks.**
  - `swift test` must PASS.
  - Run `xcodegen generate`, then the Debug build. It must succeed with no
    warnings.
  - `plutil -lint App/Resources/Localizable.xcstrings` must be OK, and
    every new key must have `de`, `fr` and `pl`.
- [ ] **Step 4:** Commit `feat: show activity and a reply box in the detail column`.
