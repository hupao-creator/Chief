# Semantic tag names and decoration

The [public name key](../../core/model/tag_names.go) applies NFKC, locale-neutral Unicode lowercase, then collapses
each run of ECMAScript whitespace to one ASCII space and trims its ends.
U+FEFF is whitespace. U+0085 and U+200B retain their identity. Runtime pool
admission, Chief task listing, Report projection and native Overview use these
rules. A match key selects a group of tasks. Stable pool IDs and exact stored
memberships distinguish older names that now have the same key.

Saved redirects can identify the original spelling of a renamed tag containing
U+FEFF. An exact active member retains its identity. A name containing U+0085
has its own match key and can be renamed independently of a space-separated name.

The Unicode Emoji 16.0 table supplies decoration. A generated name and emoji
are separate inputs. Native catalog reads preserve the original envelope,
use the available text members, and show 🏷️ for an absent or unsupported
decoration. Report sources retain their stored memberships through projection.

[Tag Agent commands and limits](../../plugins/applications/tag/README.md)
