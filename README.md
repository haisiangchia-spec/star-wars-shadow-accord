# The Shadow Accord
Clock-first Scum and Villainy companion. Public frontend; never commit private adventure packs, passwords or service-role keys.

## Run
Enable GitHub Pages from main / root, or serve this directory locally. Open index.html. Local demo is GM-only practice, not secure multiplayer. Import the private campaign pack from the GM's device.

## Development
E01/E02 first, then E03–E10. Each episode has stable IDs, prepared scenes, clocks, consequences, reveals and session notes. Actual outcomes are separate from prepared content. Position tracking is optional and not implemented by default.

## Multiplayer
Use the supplied Supabase schema, create accounts manually and configure the frontend. GM access must be enforced by RLS, not a browser password. Never publish private packs or GM notes. See schema comments.
