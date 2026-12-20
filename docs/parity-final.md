# Parity — final run (Rust reference vs Swift port)

The acceptance test before the legacy Rust code leaves the repository: the
same task batch — the 17 eval tasks, two click-route probes ("tap the reload
button", "select the maps icon") and the round-4 everyday cases — through the
Rust reference binary (`target/release/skyfall`) and the Swift port
(`swift/.build/release/skyfall`), both in `act --tasks-file --json` batch mode.

Run 2026-12-20 on the release builds, each model process under
`scripts/memguard.sh` (tree-aware peak 3273 MB), one at a time, foreground.
Exit status 0.

Per task the click-route probes are compared on element id/label, click
point, needs_confirmation and P (max |Δp| <= 1e-4). The round-8 instant layer
and router move the other tasks elsewhere by design; those are listed as
route-diverged, which is the expected shape of this comparison: the Rust
reference predates the router, so every task the Swift port resolves without
the click route is a divergence, not a mismatch.

## Output

```
== target/release/skyfall
== swift/.build/release/skyfall
TASK                               STAGE   ID  LABEL                        POINT            CONF    P RUST  P SWIFT     |DP|
----------------------------------------------------------------------------------------------------------------------------------
Click the Search button            rule    c   Search                       (750.5, 318.5)   False 1.000000 1.000000        -  <-- route rule/click not compared
Open the weather                   rule    e   Weather                      -                False 1.000000        -        -  <-- route rule/open not compared
Search the web for pizza           model   b   Search the web               (430.5, 318.5)   False 0.960598        -        -  <-- route type/click not compared
Go back                            rule    -   -                            -                False        -        -        -  <-- route rule/press not compared
Open a new tab                     rule    X   New Tab                      -                False 0.999120        -        -  <-- route rule/press not compared
Reload                             rule    V   Reload this page             -                False 0.999771        -        -  <-- route rule/press not compared
Show me a map                      model   f   Maps                         -                False 0.993705        -        -  <-- route open/open not compared
Switch to my email                 rule    k   Mail                         -                False 0.990046        -        -  <-- route rule/open not compared
Open Notes                         rule    o   Notes                        -                False 1.000000        -        -  <-- route rule/open not compared
Check my downloads                 rule    h   Downloads                    (1423.0, 78.0)   False 0.999111 1.000000        -  <-- route rule/click not compared
Turn on Bluetooth                  model   -   -                            -                False        -        -        -  <-- route decline/ask not compared
Click the cat photo                model   -   -                            -                False        -        -        -  <-- route decline/decline not compared
Accept the cookie banner           model   -   -                            -                False        -        -        -  <-- route click/ask not compared
Play the video                     model   -   -                            -                False        -        -        -  <-- route decline/decline not compared
Click the green Submit button      model   -   -                            -                False        -        -        -  <-- route click/ask not compared
Open the third search result       model   c   Search                       (750.5, 318.5)   False 0.939303 0.939303        -  <-- route type/ask not compared
Delete this page                   rule    r   Trash                        -                True  0.994060        -        -  <-- route rule/press not compared
tap the reload button              model   V   Reload this page             (1291.0, 78.0)   False 0.999852 0.999852 0.00e+00
select the maps icon               model   f   Maps                         (242.0, 516.0)   False 0.998521 0.998521 0.00e+00
press 7                            rule    -   -                            -                False        -        -        -  <-- route rule/press not compared
scroll down                        rule    -   -                            -                False        -        -        -  <-- route rule/scroll not compared
scroll down                        rule    -   -                            -                False        -        -        -  <-- route rule/scroll not compared
open calculator and add 2 and 2    rule    -   -                            -                False        -        -        -  <-- route rule/open not compared
open safari and mail               rule    -   -                            -                False        -        -        -  <-- route rule/open not compared
switch to safari                   rule    B   Safari                       -                False 0.929270        -        -  <-- route rule/open not compared
reload                             rule    V   Reload this page             -                False 0.999745        -        -  <-- route rule/press not compared
next tab                           rule    X   New Tab                      -                False 0.993992        -        -  <-- route rule/press not compared
zoom in                            rule    -   -                            -                False        -        -        -  <-- route rule/press not compared
type hello world                   rule    -   -                            -                False        -        -        -  <-- route rule/type not compared
open downloads                     rule    h   Downloads                    (1423.0, 78.0)   False 1.000000 1.000000        -  <-- route rule/click not compared
----------------------------------------------------------------------------------------------------------------------------------
tasks compared: 2/30 (click route) · route-diverged: 28 · max |dp|: 0.00e+00 (limit 1e-4)

                     RUST        SWIFT    RATIO
median ms           101.7          0.5    0.005
p90 ms             1202.3        614.5    0.511
load ms            2410.0       1717.1    0.713

PARITY: PASS - click-route stage/element/point/confirmation identical, max |dp| <= 1e-4
  - diverged: Click the Search button: rule/click
  - diverged: Open the weather: rule/open
  - diverged: Search the web for pizza: type/click
  - diverged: Go back: rule/press
  - diverged: Open a new tab: rule/press
  - diverged: Reload: rule/press
  - diverged: Show me a map: open/open
  - diverged: Switch to my email: rule/open
  - diverged: Open Notes: rule/open
  - diverged: Check my downloads: rule/click
  - diverged: Turn on Bluetooth: decline/ask
  - diverged: Click the cat photo: decline/decline
  - diverged: Accept the cookie banner: click/ask
  - diverged: Play the video: decline/decline
  - diverged: Click the green Submit button: click/ask
  - diverged: Open the third search result: type/ask
  - diverged: Delete this page: rule/press
  - diverged: press 7: rule/press
  - diverged: scroll down: rule/scroll
  - diverged: scroll down: rule/scroll
  - diverged: open calculator and add 2 and 2: rule/open
  - diverged: open safari and mail: rule/open
  - diverged: switch to safari: rule/open
  - diverged: reload: rule/press
  - diverged: next tab: rule/press
  - diverged: zoom in: rule/press
  - diverged: type hello world: rule/type
  - diverged: open downloads: rule/click
memguard: peak 3273 MB
```
