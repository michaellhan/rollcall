---
version: 2
slug: "rollcall-views"
primary_target: "Rollcall/Views"
related_targets: ["Rollcall/Views/Theme.swift","Rollcall/Views/RootView.swift","Rollcall/Views/HomeView.swift","Rollcall/Views/AskView.swift","Rollcall/Views/StoryViews.swift","Rollcall/Views/PlacesViews.swift","Rollcall/Views/DayView.swift","Rollcall/Views/SearchResults.swift","Rollcall/Views/PhotoViews.swift","Rollcall/Views/DeveloperView.swift"]
---

# Rollcall app screens

Scope: every iPhone screen (Home, Ask, Places, Stories, day, story, venue, search, photo viewer, hidden
developer menu). Mode: Operate, with Read for story pages. Audience and job: anyone looking back through their
camera roll by asking about it in words (PRODUCT.md). Constraints: native navigation, gestures and controls;
Dynamic Type; light and dark; launch hooks; must not read as Apple Photos.

## Direction contract

THESIS: A warm personal memory book. Claude is a friend who was there and writes your days back to you; photos
are taped-in prints beside the words, never a grid. Refuses the Photos look (grids, "On this day", featured
cards, pin maps) and the generic white card feed.

OWN-WORLD: Light: cream paper #F4ECDF, card #FBF6EE, ink #2B221B, ink2 #6E5F52, hairline #E2D6C5, terracotta
clay as the single accent (text #B24E33, fills #C2573A). Dark: warm walnut paper #1C1714 with the same roles.
Iowan Old Style for headings, Claude's words and captions; SF for UI controls and metadata. Prints: white mat,
slight tilt, soft double shadow, a strip of tape on hero prints.

STORY: You ask a question, Claude answers in a few warm sentences with the prints that prove it, and offers to
open the day or write it up as a story. Days are routes of named stops; Places are venues by name and visit
count; Stories are prose with real details.

FIRST VIEWPORT: Home (interim, a coordinator pick is pending): serif "Rollcall" title (long-press opens the
developer menu), the Ask box, a quiet italic status line, then days as text rows grouped by year.

FORM: Direction A, Memory Book (`.impeccable/mocks/directions/a-memory-book.html`), picked by the owner
2026-11-27. Signature move: the taped, tilted print captioned in serif italic, next to words.

FINISH: before/after in `.impeccable/shots/memory-book-{before,after}.png`; DESIGN.md not yet documented.
