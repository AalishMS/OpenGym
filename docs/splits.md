# Split Workspaces

OpenGym treats a split as an independent training workspace. Plans, completed
sessions, history, statistics, personal records, progression suggestions, and
previous-set lookups, shared blocks/weeks and independent plan progress are scoped to the active split.

## Using splits

- Open the split control in the top-right of the Home header to switch
  workspaces.
- Select `New split` to create an empty workspace.
- Select `Manage splits` to rename or permanently delete a split.
- Up to five active splits are supported. Names are 1–24 characters and must be
  unique for the account, ignoring letter case.
- Deleting the active split requires choosing its replacement first. The dialog
  shows how many plans and sessions will be removed.

The active selection is synchronized across the account on the normal sync
cadence. Every split remains cached locally, so switching works offline.

Splits work the same with no account (local-only use and the offline-only
build): create, rename, switch, delete and install presets, up to
the same five. The splits have a null owner and the active one is filed under
the `local` preference key. Signing in later adopts every live split into the
account with everything in it; a split deleted without an account leaves the
device instead. An account holds at most five live splits: the server
refuses one more, sync sets it aside with its children while everything else
uploads, and the account row and Manage splits say *Your account allows 5
splits. Delete one to sync <name>.* Deleting a split lets the next sync
upload it. DESIGN.md, Accounts On This Device, has the details.

## Data behavior

`SplitProvider` owns the available splits and active selection. Plan and session
providers listen to it and reload their split-scoped repository views when the
selection changes. A workout already in progress retains the split from its
plan.

Split deletion is irreversible in the product. Locally and in Supabase it is
represented by durable tombstones so an offline device cannot restore deleted
workout data during a later sync.

Backups use format version 6 and include all splits, intended block lengths,
allocated weeks, per-plan available/active weeks, linked logs, owner provenance
and the active selection. Versions 1–5 are normalized on import;
foreign/unknown-provenance copies receive new IDs. Global settings remain account-wide;
sample data affects only the active split, while Clear All Data removes workout
data across every split without deleting the split profiles. Restoring a
backup, clearing the current split and Clear All Data first sync with the
server, so they also replace rows only the server has; signed in and offline,
they refuse with a message and change nothing.

## Blocks and workout progress

A new workspace's Block 1 has an intended length of four weeks
(`kDefaultBlockWeeks`), allocating only Week 1. The default split is
bootstrapped with a one-week Block 1 before it has any plan; its first plan
raises that block to four weeks unless the user already renamed or resized it. Blocks and week identities are
shared; available weeks and active progress are independent for each workout.
A block's chosen length is its intended duration, not a request to allocate
all weeks upfront. A four-week block starts with Week 1. Logging Push creates
or reuses its next slot and reveals it only for Push; Pull remains unchanged.
Each later week inherits that workout's preceding completed week within the
block. A new block's Week 1 retains matching Week 1 inheritance from the
preceding block. Set values follow that inheritance; the exercises themselves
carry over from the workout's most recent log, with plan edits made since
applied (see DESIGN.md).

Only logging advances progress. After the intended final week, the next
ordinary entry offers the existing boundary choices; dismissal keeps the result
and Choose next week action. Add week extends the shared intended duration and
moves only the choosing workout. The strip cannot add future weeks early.
New/duplicated/Coach-added plans choose their start from intended weeks, with
allocation deferred until saving; existing plan edits retain their position.

Create, edit (rename, extend and shorten), delete and reorder blocks, or extend
a block at its boundary. Blocks can be managed from the workout screen's block
menu and from the plan editor (the new-plan starting-week sheet, and the
*Training block* field when editing a plan), and from Home's *Duplicate plan*
sheet, which is the same starting-week sheet. Edit block can shorten a block
down to the highest week anything has reached (a week with a workout, a plan's
active or available week, or an allocated week row); it never removes weeks that
were reached, and shortening or extending allocates no week rows. *Delete block*
appears in Edit block and is enabled only for a block with no workouts logged in
it and no plan currently positioned in it, and never for a split's last block;
otherwise it stays visible but disabled with the reason beneath it. Deleting
confirms first and tombstones the block and its weeks; the other blocks keep
their order. Week rename/reorder is unavailable. For a signed-in account
shortening and deleting appear only once the server supports training schema 4
(`supabase/migrations/20261116120000_block_lifecycle.sql`); until then blocks
are grow-only and cannot be deleted, as before. Deleting a signed-in block calls
a guarded server function, so it needs a connection and can still be refused if
the block is in use on another device. Once an account is at schema 4, app
versions that predate it stop syncing until updated. If another device deletes
a block this device still uses (a workout logged in it, or a plan positioned in
it), the live work moves into a successor block rather than being deleted with
it. This rescue applies to local-only data and to an account at schema 4; below
schema 4 the older behaviour applies and the live work in the deleted block is
deleted with it. A block whose planned length is below its highest allocated week is healed
up to that week during normalization. Rescue keeps every live workout in the
deleted block, including history of deleted plans, so a rescued block cannot be
deleted while it holds them. If a block cannot be rescued cleanly the older
behaviour applies, which deletes the live workouts in it, and the skip is logged
with the block ID and reason. A block-length change made offline by an app
version older than schema 4 is not carried over if another device has since set
the length at schema 4 (weeks already reached are still kept by the heal step),
and device clocks decide which length edit is newest. History still
includes every completed live session by date across blocks, even when its
original plan no longer exists. Exact-session resume keeps duplicate logs and
nonactive started drafts distinct. See [DESIGN.md](../DESIGN.md) for inheritance,
completion recovery, backup ownership and the irreversible account compatibility
boundary. The server API is covered by `supabase/tests/training_blocks/`;
live-project and device checks are listed in
[online support verification](online_support_verification.md).
