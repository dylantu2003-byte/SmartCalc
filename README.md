# SmartCalc for Apple Watch

A calculator for Apple Watch that also understands plain-English questions. It's written in Swift and SwiftUI and needs watchOS 10 or later.

## What it does

Swipe up and down, or turn the Digital Crown, to move between five pages:

| Page | What it does |
|---|---|
| **Calculator** | Works like a school math calculator. **a/b** makes a stacked fraction, and the number you just typed becomes its top. **xʸ** makes a raised exponent. While you're inside a box, **=** turns into **→**, which moves to the next box. Typing **+ − × ÷** also ends an exponent. Answers are exact (1/2 + 1/3 = 5/6, with ≈ 0.8333 underneath), and a live preview shows the answer as you type. **Tap an answer to see the steps.** **fn** swaps the top row for **( ) √ abc ÷**. **abc** shows letters (x, y, z, a, b, c…, π, and **A–Z** for the rest) plus an **=** sign, so you can type an equation like 2x + 3 = 11 on the keypad; the green key then says **Solve**. |
| **Solve** | Write a problem with your finger (Scribble), say it, or type it, for example `3(x − 2) = 2x + 5`, `x² − 5x + 6 = 0`, `1/2 + 1/3` or `(x + 1)(x − 1)`. You get the answer and every step: common bottom numbers, powers written out, moving terms across, factoring, the quadratic formula, and a check at the end. |
| **Ask** | Tap the field, then speak, scribble or type a question (see the examples below). The answer is saved to History, and you can send it to the calculator. |
| **Tip** | Tap **Bill** to enter the amount. Then tap the Tip % or People wheel and turn the Crown. It shows the tip, the total and each person's share. |
| **History** | Your last 100 answers. Tap one to send it to the calculator, swipe left to delete it. |

Things you can ask:

- `15% tip on 84.50 split 3 ways`, `tip 20% on 60`, `split 120 between 4 people`
- `20% off 79.99`, `20% of 150`, `40 is what percent of 160`, `percent change from 50 to 75`
- `5 miles in km`, `72 f to c`, `10 kg in lbs`, `how many cups in a gallon`, `100 km/h to mph`
- `twelve times seven plus three`, `square root of 144`, `2 to the power of 10`, `half of 250`

Units it knows: length, weight, volume (including cooking measures), speed, time and temperature.

What Solve can do: arithmetic with fractions, powers and roots; equations with x, x², x³ and up to x¹² (exact answers by factoring where possible, otherwise decimals); simplifying; and calculus on polynomials: derivatives (`d/dx x³ − 3x`), integrals (`∫ 2x dx`, `integral of x² from 0 to 3`) and minimums or maximums (`minimum of x² − 4x + 1`). It also solves two equations with two letters (`2x + y = 5, x − y = 1`), inequalities (`2x + 3 < 11`, `x² − 5x + 6 < 0`, or in words like "is at least") and trig equations in degrees (`sin(x) = 0.5`, `2sin(x) + 1 = 0`). Other problems use one unknown letter at a time. The calculator's abc keys include **d/dx ∫ min max** for the same problems.

The Apple Watch has no camera, so you can't photograph a problem like in Photomath. Writing it with Scribble is the watch equivalent.

## Files

If you have [XcodeGen](https://github.com/yonaskolb/XcodeGen) on a Mac (`brew install xcodegen`), running `xcodegen generate` in this folder creates `SmartCalc.xcodeproj` for you. Otherwise, add the files by hand as described below.

All 13 files in the `SmartCalc` folder go into the Xcode project:

| File | Contents |
|---|---|
| `SmartCalcApp.swift` | App entry point and the five-page layout |
| `CalculatorView.swift` | Keypad, display and the steps sheet |
| `CalculatorModel.swift` | Keypad logic, including fraction and exponent boxes and the cursor |
| `MathViews.swift` | Draws math: stacked fractions, exponents, roots and steps |
| `SolveView.swift` | The Solve page |
| `MathSolver.swift` | Step-by-step solving: fractions, powers, linear and quadratic equations |
| `MathExpr.swift` | Reads problems and lays them out for drawing |
| `ExactMath.swift` | Exact fractions, so answers stay as 5/6 instead of 0.8333 |
| `AskView.swift` | The Ask page |
| `TipView.swift` | The tip splitter and its number pad |
| `HistoryView.swift` | History page and saved history |
| `MathEngine.swift` | Decimal expression evaluator (used by Ask) and number formatting |
| `SmartParser.swift` | Plain-English understanding and unit conversion |

## Putting it on your watch

You need a **Mac with Xcode**, an **iPhone paired with the watch**, and an **Apple ID**.

### 1. Make an empty watch project

1. Install **Xcode** from the Mac App Store (it's free).
2. Open Xcode, then go to **Xcode → Settings → Accounts**. Click **+** and sign in with your Apple ID.
3. Go to **File → New → Project…**, pick the **watchOS** tab, choose **App**, and click **Next**.
4. Fill in the form:
   - Product Name: `SmartCalc`
   - Team: your name (Personal Team). For the simulator only, **None** is fine, and you don't need to sign in.
   - Organization Identifier: something unique, like `com.yourname`
   - Watch-only App
   - Interface **SwiftUI**, Language **Swift**
5. Click **Next** and save it anywhere.

### 2. Add the code

1. In the left sidebar, open the **SmartCalc Watch App** folder.
2. Delete the two `.swift` files Xcode created there, `ContentView.swift` and the one ending in `App.swift`. Choose **Move to Trash**.
3. Drag all 13 `.swift` files from this `SmartCalc` folder into that **SmartCalc Watch App** folder in Xcode.
4. In the dialog that appears, tick **Copy items if needed** and make sure the **SmartCalc Watch App** target is ticked. Then click **Finish**.

### 3. Try it in the simulator

At the top of the Xcode window, pick an Apple Watch simulator. Then press **⌘R** or click the **▶** Run button.

If no Apple Watch simulator is listed, go to **Xcode → Settings → Components** and click **Get** next to watchOS.

### 4. Install it on your real watch

1. Connect your iPhone to the Mac with a cable and tap **Trust** on the phone.
2. Turn on Developer Mode on the **iPhone**: Settings → Privacy & Security → Developer Mode. The phone restarts.
3. Turn on Developer Mode on the **watch**: Settings → Privacy & Security → Developer Mode. The watch restarts too.
4. In Xcode, pick your watch at the top of the window and press **⌘R**. The first install can take several minutes while Xcode prepares the watch.

**If something goes wrong:**

- **Signing error:** select the project in the sidebar, open **Signing & Capabilities**, and choose your Team. If the bundle ID is "not available", change it to something more unique.
- **"Untrusted Developer" on the watch or phone:** on the iPhone, go to Settings → General → VPN & Device Management, then trust your Apple ID.
- **Watch is on an older watchOS:** in the target's **General** tab, set **Minimum Deployments** to the watch's version. It must be 10.0 or later.
- **Free Apple ID:** the app stops opening after **7 days**. Press ⌘R again to reinstall it. A paid Apple Developer account ($99/year) removes this limit and lets you publish to the App Store.

## No Mac? Let GitHub build it

Each push to this repository starts the **Build** workflow ([.github/workflows/build.yml](.github/workflows/build.yml)) on one of GitHub's free Mac machines. It:

1. Runs the logic tests in [ci/LogicTests/main.swift](ci/LogicTests/main.swift): the math engine, the Ask parser, unit conversions and the keypad.
2. Generates the Xcode project from [project.yml](project.yml) with XcodeGen and builds the watch app.
3. Opens the app in the Apple Watch simulator and takes screenshots of each page ([ci/run-in-simulator.sh](ci/run-in-simulator.sh)).

To see the results, open the repository's **Actions** tab on GitHub and click the latest run. The screenshots and logs are under **Artifacts → results**.

This proves the app builds and works, but it can't put it on your wrist. For that, use TestFlight or a real Mac; see below.

## No Mac? Rent one in the cloud from Windows

A cloud Mac is a real Mac in a data center that you control from your PC. You can build the app and run it in the Apple Watch simulator. You can't plug your iPhone into it, though, so it can't install the app on your real watch directly (see the end of this section).

### 1. Rent the Mac (MacinCloud, pay-as-you-go)

1. Go to <https://www.macincloud.com> and choose the **Pay-As-You-Go** plan. It's about $1/hour, bought as prepaid hours. Check the live price at checkout.
2. Pick a server with a recent Xcode (version 15 or later). Pay at checkout.
3. MacinCloud emails you the server address, username and password. Some plans also give you a `.rdp` file to download.

Pay-as-you-go doesn't give you admin rights. Xcode and the watchOS simulator are advertised as installed. If the simulator is missing and Xcode asks for an admin password, ask MacinCloud support to install the watchOS simulator.

### 2. Connect from Windows

1. Press **Start**, type **Remote Desktop Connection**, and open it. Or double-click the `.rdp` file from MacinCloud.
2. Enter the server address, click **Connect**, then enter the username and password from the email.
3. A Mac desktop opens in a window. In it, the **Windows key** usually acts as the Mac **⌘ Command** key.

### 3. Copy the project over

1. On Windows, upload `SmartCalc.zip` somewhere you can reach from a browser, such as Google Drive, OneDrive, or an email to yourself.
2. On the cloud Mac, open **Safari** and download it. Double-click it in **Downloads** to unzip it.
3. Sign out of that account in Safari afterwards. It's a rented computer.

### 4. Build and run

Follow steps 1–3 of "Putting it on your watch" above: make the project, add the 13 files, and run it in the Apple Watch simulator. You don't need to sign in to Xcode with your Apple ID for the simulator.

If Xcode shows a red error, copy the message: select it and press ⌘C (Windows key + C). Paste it to Claude for a fix.

When you're done, quit Xcode and **log out** of the Mac with Apple menu → Log Out. Check how MacinCloud counts your hours.

### Alternative: Scaleway

[Scaleway](https://www.scaleway.com/en/hello-m1/) rents a whole Mac mini with admin rights, from about €0.11/hour. You pay for at least 24 hours (about €2.60 for an M1). You connect with a VNC app such as RealVNC Viewer instead of Remote Desktop. Use it if MacinCloud's server is missing something you need.

### Getting it onto your real watch from a cloud Mac

You can't plug your iPhone into a cloud Mac, so the free 7-day install won't work there. Instead:

1. Join the Apple Developer Program ($99/year).
2. In Xcode on the cloud Mac, use **Product → Archive** and upload the build to **App Store Connect**.
3. Install Apple's **TestFlight** app on your iPhone and install SmartCalc from there. Watch apps install onto the paired watch.

Or borrow a real Mac for half an hour and use the free cable method above.
