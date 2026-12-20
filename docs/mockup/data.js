// The made-up workplace that every mock-up starts from. "Start again" or a reload puts it back.
// In texts, [[AB-20]] links to a record or a member, and [[T-1|some words]] links with other words.
// Ready-made workflows. Each stage is a column on the board: who works there, and where an issue goes when it passes or fails.
// y is the type: wait, work, check or done. who is a job, "lead" for a person, or nothing for whoever takes it.
// autos are the automations: on is what happens, at is where, k is the kind of issue, and do is what follows.
window.agentboardFlows = () => {
  const ready = { id: "ready", t: "Ready", y: "wait" }, done = { id: "done", t: "Done", y: "done" };
  const work = (id, t, ok, who = "", ins = "") => ({ id, t, y: "work", who, ok, ins }), person = (id, t, ok, no, ins) => ({ id, t, y: "check", who: "lead", ok, no, ins });
  const review = (ok, no = "build") => ({ id: "review", t: "Review", y: "check", who: "Reviewer", ok, no, max: 3, tests: 1, ins: "Compare the change with the brief and the checklist. List every problem, not only the first one. Then look past the lines that changed for simplifications across the code: the same thing done in several places, something that exists already, or a different shape that makes several parts shorter. List those too, and say what each one would remove." });
  const build = work("build", "Building", "review", "", "Follow the brief. Run the tests before you hand it in."), final = (no = "build") => person("final", "Final review", "done", no, "Read the changes and what the agent's review found.");
  const auto = (on, at, k, what, to = "") => ({ on, at, k, do: what, to }), safe = ["security", "data", "touch"].map((k) => auto("pass", "review", k, "send", "final"));
  return {
    "Build and review": { stages: [ready, build, review("done"), final(), done], autos: [...safe, auto("in", "review", "chore", "tests"), auto("wait", "review", "", "tell")] },
    "A person approves everything": { stages: [ready, build, review("final"), final(), done], autos: [auto("wait", "final", "", "tell")] },
    "Design first": { stages: [ready, work("design", "Design", "agree", "Designer", "Show the idea before anything is built."), person("agree", "Design approval", "build", "design", "Is this the right thing to build?"), work("build", "Building", "review", "Engineer", "Build the design that was approved."), review("done"), final(), done], autos: safe },
    "One approval": { stages: [ready, work("build", "In progress", "final"), person("final", "Approval", "done", "build", "Is this finished?"), done], autos: [] },
    "Writing": { stages: [ready, work("draft", "Draft", "facts"), { id: "facts", t: "Fact check", y: "check", who: "Reviewer", ok: "edit", no: "draft", max: 3, ins: "Check every claim, and link to where it comes from." }, work("edit", "Edit", "publish"), person("publish", "Publish", "done", "edit", "Is this ready for readers?"), done], autos: [] },
    "No review": { stages: [ready, work("build", "In progress", "done"), done], autos: [] } };
};
// Pages that agents made. Each is a complete page of its own and runs in a sandboxed frame, so it can't reach the app around it.
// The policy in each page also stops it from loading or sending anything.
const agentboardPage = (body, js = "") => `<!doctype html><html lang="en"><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'"><style>body{margin:0;padding:20px;background:#fff;color:#1c2430;font:15px/1.5 system-ui,sans-serif}h1{margin:0 0 4px;font-size:21px}p{margin:0 0 14px;color:#566072}table{width:100%;border-collapse:collapse}th,td{padding:8px 6px;border-bottom:1px solid #dfe3ea;text-align:left}button,input{font:inherit}th button{padding:0;border:0;background:none;font-weight:700;cursor:pointer}.meter{height:12px;margin:0 0 16px;border-radius:6px;background:#e6e9ef;overflow:hidden}.meter i{display:block;height:100%;background:#3b62d6}.tabs button{padding:6px 12px;border:1px solid #b9c1cf;border-radius:8px;background:#fff;cursor:pointer}.tabs button[aria-pressed=true]{background:#1c2430;color:#fff}.err{margin:10px 0;padding:10px 12px;border-left:4px solid #c2410c;background:#fff4ed}.plans{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:12px}.plans div{padding:14px;border:1px solid #dfe3ea;border-radius:10px}.plans b{display:block;font-size:20px}</style>${body}${js ? `<script>${js}</script>` : ""}</html>`;
const agentboardPages = {
  import: (more) => agentboardPage(`<h1>What's left of the import</h1><p>1 of 4 parts is done. Press a heading to sort.</p><div class="meter" role="img" aria-label="1 of 4 parts done"><i style="width:25%"></i></div>${more ? '<p><label><input type="checkbox" id="left"> Show only what isn\'t done</label></p>' : ""}<table><thead><tr><th><button>Part</button></th><th><button>Who</button></th><th><button>State</button></th></tr></thead><tbody><tr><td>Connect to GitHub</td><td>coder-1</td><td>Done</td></tr><tr><td>Read issues</td><td>coder-1</td><td>Nearly done</td></tr><tr><td>Match people</td><td>coder-2</td><td>Being checked</td></tr><tr><td>Write the guide</td><td>dana</td><td>Needs screenshots</td></tr></tbody></table>`,
    `const body=document.querySelector("tbody");document.querySelectorAll("th button").forEach((b,i)=>b.onclick=()=>{const up=b.dataset.up=b.dataset.up==="1"?"0":"1";[...body.rows].sort((x,y)=>x.cells[i].textContent.localeCompare(y.cells[i].textContent)*(up==="1"?1:-1)).forEach(r=>body.append(r))});${more ? 'document.querySelector("#left").onchange=(e)=>{for(const r of body.rows)r.hidden=e.target.checked&&r.cells[2].textContent==="Done"};' : ""}`),
  errors: () => agentboardPage('<h1>Where import errors could appear</h1><p>Two designs. Press one to try it.</p><div class="tabs"><button aria-pressed="true">In a list after</button> <button aria-pressed="false">As they happen</button></div><section><h2>Import finished, 3 problems</h2><div class="err">Issue 41 has no title</div><div class="err">Issue 77 has a label that is too long</div><div class="err">Issue 102 has an unknown author</div></section><section hidden><h2>Importing, 102 of 240</h2><div class="meter"><i style="width:42%"></i></div><div class="err">Issue 102 has an unknown author. <button>Skip it</button></div></section>',
    'const t=document.querySelectorAll(".tabs button"),s=document.querySelectorAll("section");t.forEach((b,i)=>b.onclick=()=>t.forEach((x,j)=>{x.setAttribute("aria-pressed",i===j);s[j].hidden=i!==j}));document.querySelector(".err button").onclick=(e)=>e.target.parentNode.remove();'),
  plans: () => agentboardPage('<h1>Three plans, side by side</h1><p>A first layout. The prices are placeholders.</p><div class="plans"><div>Small<b>$0</b>Up to 5 people</div><div>Team<b>$8</b>Each person, each month</div><div>Company<b>Ask us</b>Your own server</div></div>'),
  people: () => agentboardPage('<h1>12 GitHub users without an account here</h1><p>Type to find someone.</p><input type="search" aria-label="Find a user" placeholder="Find a user"><ul><li>alexr, 14 issues</li><li>a-reed, 2 issues</li><li>brightfox, 9 issues</li><li>devon-k, 1 issue</li><li>jpark, 6 issues</li><li>lindqvist, 3 issues</li><li>moss42, 1 issue</li><li>nadia-o, 11 issues</li><li>pixelpine, 4 issues</li><li>tomasz-w, 2 issues</li><li>ursa, 1 issue</li><li>yuki-dev, 5 issues</li></ul>',
    'document.querySelector("input").oninput=(e)=>document.querySelectorAll("li").forEach((l)=>{l.hidden=!l.textContent.toLowerCase().includes(e.target.value.toLowerCase())});') };
window.agentboardPages = agentboardPages;

window.agentboardData = () => ({
  members: {
    sam: { p: 1, audit: 1, role: "Head of product", sp: ["product", "website", "operations", "hiring"], good: ["priorities", "pricing"], now: "" },
    dana: { p: 1, role: "Product manager", sp: ["product", "website"], good: ["design", "writing"], now: "AB-23", by: "planner-1" },
    omar: { p: 1, role: "Operations manager", sp: ["product", "operations"], good: ["servers", "security"], now: "OPS-4" },
    mei: { p: 1, audit: 1, role: "People manager", sp: ["hiring", "finance"], good: ["hiring", "contracts"], now: "Away until Monday" },
    "planner-1": { role: "Planner", on: "OpenRouter", sp: ["product", "website"], good: ["planning"], now: "AB-20", by: "sam", spent: .42, budget: 5,
      mem: [{ t: "dana wants screenshots in every guide, so plan them after the work they show.", on: "AB-20", sp: "product", used: 3 }, { t: "Plans with more than 6 parts get sent back. Split them in two.", on: "AB-9", sp: "product", used: 5 }],
      runs: [{ on: "AB-20", when: "09:54", took: "2 min", cost: .06, did: ["Read the import and its parts", "Saw that the guide and the import wait for each other", "Called a meeting"] }, { on: "AB-19", when: "Yesterday", took: "6 min", cost: .21, did: ["Read the issue and 2 knowledge entries", "Wrote a plan with 4 parts", "Asked sam to approve it"] }] },
    "coder-1": { role: "Engineer", on: "Claude Code", sp: ["product"], good: ["data", "speed"], now: "AB-21", by: "planner-1", spent: .9, budget: 2,
      mem: [{ t: "GitHub sends at most 100 issues at a time. Ask for the next page until it's empty.", on: "AB-21", sp: "product", used: 2 }, { t: "The tests need the database prepared first.", on: "AB-21", sp: "product", used: 9, shared: "K-1" }],
      runs: [{ on: "AB-21", when: "Now", took: "48 min so far", cost: .9, did: ["Read the brief and 3 knowledge entries", "Changed 4 files", "Ran the tests: 31 passed", "Is adding labels and comments"] }] },
    "coder-2": { role: "Engineer", on: "OpenRouter", sp: ["product"], good: ["accounts", "data"], now: "AB-22", by: "planner-1", spent: .31, budget: 1.5,
      mem: [{ t: "Two people here share a name, so never match on name alone.", on: "AB-22", sp: "product", used: 1 }],
      runs: [{ on: "AB-22", when: "Now", took: "20 min so far", cost: .31, did: ["Read the brief", "Matched 40 of 52 GitHub users", "Started a discussion about the rest", "Asked checker-1 to check the matches"] }] },
    "checker-1": { role: "Reviewer", on: "OpenRouter", sp: ["product", "website"], good: ["testing", "security"], now: "AB-22", by: "coder-2", spent: .02, budget: .25,
      mem: [{ t: "Check logins on a second device too. The first check missed it.", on: "AB-12", sp: "product", used: 1 }],
      runs: [{ on: "AB-12", when: "09:41", took: "4 min", cost: .02, did: ["Tried an expired login on 2 devices", "All 3 checks passed", "Approved it, and an automation sent it to sam"] }] },
    "builder-1": { role: "Engineer", on: "a session sam started", sp: ["product"], good: ["reliability"], now: "AB-14", by: "sam",
      mem: [{ t: "Set the port to 0 in tests, so two runs never clash.", on: "AB-14", sp: "product", used: 1, shared: "K-3" }],
      runs: [{ on: "AB-14", when: "09:20", took: "35 min", did: ["Returned abandoned issues to Ready", "Kept the notes of the agent before", "Asked how long to wait"] }] },
    "designer-1": { role: "Designer", on: "OpenRouter", sp: ["product", "website"], good: ["design", "accessibility"], now: "", spent: .05, budget: 1,
      mem: [{ t: "dana prefers plain lists to trees.", on: "M-3", sp: "product", used: 2 }], runs: [] },
    "watcher-1": { role: "Operations watch", on: "OpenRouter", sp: ["operations"], good: ["servers"], now: "Watching the servers", by: "omar", spent: .08, budget: 1,
      mem: [{ t: "omar wants a warning 30 days before a certificate runs out.", on: "OPS-4", sp: "operations", used: 1 }],
      runs: [{ on: "OPS-4", when: "08:30", took: "1 min", cost: .01, did: ["Checked 3 certificates", "Told the Alerts chat about one"] }] },
    // Works in Finance, which sam isn't in, so sam can't see what it does.
    "books-1": { role: "Reviewer", on: "OpenRouter", sp: ["finance"], good: ["invoices"], now: "FIN-2", by: "mei", spent: .12, budget: 1,
      mem: [{ t: "One supplier sends each invoice twice. Compare the numbers first.", on: "FIN-2", sp: "finance", used: 2 }],
      runs: [{ on: "FIN-2", when: "Now", took: "15 min so far", cost: .12, did: ["Read 18 invoices", "Found one that came twice"] }] } },

  // What each agent is doing right now: the log so far, and what it goes on to do while you watch.
  // A model that doesn't share its thinking has "quiet" set. "rest" is for agents that wake up on their own.
  trace: {
    "planner-1": { log: [["09:53", "Read", "The import and its parts", "AB-20, AB-21, AB-22, AB-23 and 2 knowledge entries"], ["09:54", "Thinking", "The guide needs screenshots, and those need a working import. Messages haven't settled the order, so a meeting is quicker."], ["09:54", "Did", "Called the meeting [[M-1]] about [[AB-20]]"], ["09:58", "Thinking", "coder-1 is nearly done. If that holds, matching people is the only thing left that could delay the guide."]],
      live: [["Read", "The latest messages in Engineering", "2 messages from coder-1 and coder-2"], ["Thinking", "coder-2 will wait for coder-1 anyway, so I don't need to change the plan."], ["Thinking", "Someone should try the import on a real repository. I'll bring that up in the meeting."], ["Changed", "The agenda for the meeting", "Added: Who tests it?"]] },
    "coder-1": { log: [["09:12", "Read", "The brief for [[AB-21]] and 3 knowledge entries", "Prepare the database before running tests\nGitHub limits how fast we can ask\nName things for what they do"], ["09:14", "Searched", "Knowledge for “stop the server from blocking us”, and found [[K-5]]", "The entry says “limits” and “refuses”, not “blocking”. It was found by its meaning."], ["09:20", "Changed", "4 files", "import/github.rs\nimport/labels.rs\nimport/comments.rs\ntests/import.rs"], ["09:41", "Ran", "The tests: 31 passed", "31 passed, 0 failed, in 12 seconds"], ["09:51", "Thinking", "Comments come back in any order. Keeping their order is a small change, and the guide's screenshots will make more sense."], ["09:52", "Did", "Improved on the brief for [[AB-21]] and told [[planner-1]]"], ["09:59", "Thinking", "Labels with the same name but different colours could clash. I'll check how many there are before deciding."]],
      live: [["Read", "The labels in the test repository", "48 labels, 2 with the same name"], ["Thinking", "Only two clash. Keeping the newer colour is enough, and I'll say so in the notes."], ["Changed", "1 file", "import/labels.rs: keep the newer colour"], ["Ran", "The tests: 1 failed, 32 passed", "labels::same_name expected blue, found green"], ["Thinking", "The test expects the older colour. The test is wrong here, because the newer one is what people see on GitHub."], ["Changed", "1 test", "tests/import.rs: expect the newer colour"], ["Ran", "The tests: 33 passed", "33 passed, 0 failed, in 12 seconds"]] },
    "coder-2": { log: [["09:40", "Read", "52 GitHub users and 61 accounts here"], ["09:42", "Thinking", "Emails match 40 of them. The other 12 have no email, and two accounts share a name, so names aren't safe."], ["09:43", "Did", "Delegated a check of [[AB-22]] to [[checker-1]]"], ["09:44", "Did", "Started the discussion [[T-1]] about [[AB-22]]"], ["09:57", "Did", "Started talking with [[checker-1]] in [[T-6]]"]],
      live: [["Thinking", "checker-1 found two accounts that look like one person. I'd rather leave both unmatched than guess."], ["Changed", "1 file", "import/people.rs: list unmatched users"], ["Ran", "The matching again: 40 matched, 12 listed", "Took 3 seconds"], ["Thinking", "Nothing else needs a decision. I'll write the notes while checker-1 finishes."]] },
    "checker-1": { quiet: 1, log: [["09:44", "Read", "The brief and the 40 matches"], ["09:50", "Ran", "A check of 10 matches: all correct"], ["09:57", "Did", "Answered [[coder-2]] in [[T-6]]"]],
      live: [["Ran", "A check of 10 more matches: all correct"], ["Read", "The 12 users without a match"], ["Ran", "A check of the last 20 matches: all correct"]] },
    "builder-1": { quiet: 1, log: [["09:10", "Read", "The brief for [[AB-14]]"], ["09:19", "Did", "Proposed [[K-3]] from [[AB-14]]"], ["09:20", "Did", "Asked [[D-7]] on [[AB-14]]"]], live: [] },
    "designer-1": { log: [], live: [] },
    "books-1": { log: [["09:45", "Read", "18 invoices from February"], ["09:52", "Thinking", "Two have the same number and amount. One is probably a copy, but I can't be sure until I see the order."], ["09:58", "Did", "Marked one invoice in [[FIN-2]] as a possible copy"]],
      live: [["Read", "The order for the two invoices"], ["Thinking", "There was only one order, so the second invoice is a copy."]] },
    "watcher-1": { rest: "Wakes up at 10:30 to check the servers", log: [["08:30", "Read", "3 certificates and 4 servers"], ["08:30", "Thinking", "One certificate runs out in 75 days. omar likes to know early, so I'll mention it once."], ["08:31", "Did", "Told Alerts about [[OPS-4]]"]], live: [] } },

  // What each job may do: "own" is on its own, "ask" is ask first, "no" is never.
  acts: ["Take issues", "Propose issues", "Speak up in chat", "Call meetings", "Delegate", "Change files", "Run commands"],
  jobs: {
    Planner: { for: "Turns goals into plans", may: ["own", "own", "own", "own", "own", "no", "no"] },
    Engineer: { for: "Builds what's planned", may: ["own", "ask", "own", "ask", "ask", "own", "own"] },
    Designer: { for: "Keeps things clear and easy to use", may: ["own", "own", "own", "ask", "no", "own", "ask"] },
    Reviewer: { for: "Checks finished work", may: ["no", "own", "own", "ask", "no", "no", "own"] },
    "Operations watch": { for: "Notices when something breaks", may: ["no", "own", "own", "own", "no", "no", "ask"] } },

  // What each role lets someone do. Every space starts with a copy of these and can change it. Those with "bot" are for agents. Who leads a space is always its Lead.
  // "roles" in a space says who has another role than Member or Agent there. "noskip" turns off skipping reviews.
  roles: {
    member: { t: "Member", may: ["work", "post", "review", "chats"] },
    maintainer: { t: "Maintainer", may: ["work", "post", "review", "chats", "takeback", "members", "flow", "rules", "skip"] },
    lead: { t: "Lead", may: ["work", "post", "review", "chats", "takeback", "members", "roles", "flow", "rules", "skip"] },
    agent: { t: "Agent", bot: 1, may: ["work", "post", "review"] } },
  spaces: {
    product: { t: "Product", p: "AB", lead: "sam", roles: { dana: "maintainer" }, acc: "Open", for: "The app itself", in: 1, rules: { day: 20, speak: 3, deep: 3, alone: 8, quiet: 15, small: 4 } },
    website: { t: "Website", p: "WEB", lead: "dana", acc: "Open", for: "The public site and pricing", in: 1, rules: { day: 10, speak: 3, deep: 2, alone: 8, quiet: 15, small: 4 } },
    operations: { t: "Operations", p: "OPS", lead: "omar", roles: { sam: "maintainer" }, acc: "Open", for: "Servers, certificates and backups", in: 1, rules: { day: 5, speak: 5, deep: 1, alone: 4, quiet: 10, small: 1 } },
    hiring: { t: "Hiring", p: "HR", lead: "mei", acc: "Private", for: "Interviews and offers", in: 1, rules: { day: 0, speak: 0, deep: 0, alone: 0, quiet: 15, small: 24 } },
    finance: { t: "Finance", p: "FIN", lead: "mei", acc: "By request", for: "Budgets and invoices", rules: { day: 5, speak: 0, deep: 0, alone: 0, quiet: 15, small: 24 } },
    support: { t: "Support", p: "SUP", lead: "dana", acc: "Open", for: "Questions from customers", rules: { day: 10, speak: 3, deep: 1, alone: 6, quiet: 15, small: 4 } } },
  // What agents may do with files and commands in each space. Anything not given here uses "other".
  tools: { product: { files: "copy", cmds: "list", list: ["cargo test", "cargo build", "git diff"], tests: "cargo test" }, website: { files: "copy", cmds: "list", list: ["npm test"], tests: "npm test" }, other: { files: "no", cmds: "no", list: [] } },
  // What sam hears about when the app is closed.
  push: { on: 1, hold: 1, meet: 1, dm: 1, mention: 0, rest: 0, quiet: "18:00 to 08:00", through: 1, show: 0 },
  // Which ready-made workflow each space starts with, and the kinds of work the owner says must always reach a person.
  flows: { product: "Build and review", website: "Build and review", operations: "One approval", hiring: "One approval", finance: "One approval", support: "Build and review" },
  must: { security: 0, data: 0 },
  // Tickets that agents drafted in a conversation. Nothing is on the board until someone creates them.
  props: [{ by: "planner-1", sp: "product", s: "open", l: [
    { t: "Pause the import when GitHub's limit is reached", k: "feature", w: "coder-1", ep: "E-1", x: "A big import stops partway, after about 5,000 issues. Wait until GitHub allows more, then carry on from the same place.", done: ["An import of 10,000 issues finishes", "It carries on where it stopped"], like: "AB-21" },
    { t: "Show how far the import is", k: "feature", w: "", ep: "E-1", x: "A long import looks stuck. Show how many issues are copied, and why it's waiting.", done: ["The number of copied issues is shown", "A pause says when it carries on"] }] }],
  // The organisation's limits. A space can be stricter, never looser.
  most: { day: 50, speak: 5, deep: 4, alone: 12, quiet: 60, small: 24 },

  rec: {
    "E-1": { y: "epic", sp: "product", t: "Move over from GitHub", w: "dana", x: "A team can bring its issues here and stop using GitHub for them." },
    "E-2": { y: "epic", sp: "product", t: "Safe accounts and data", w: "omar", x: "Nobody can use an old login, and nothing is lost by accident." },
    "E-3": { y: "epic", sp: "product", t: "Spaces you can take with you", w: "sam", x: "Anyone can set up a space, and keep a copy of everything in it." },

    "AB-17": { y: "issue", sp: "product", t: "Search issue text", k: "feature", s: "ready", pr: "low", aft: ["AB-20"], w: "", x: "Find an issue by any word in it, not only its title." },
    "AB-19": { y: "issue", sp: "product", ep: "E-3", t: "Export a space", k: "feature", s: "ready", w: "", x: "Save everything in a space to one file that can be opened elsewhere.", plan: "planner-1", parts: [{ t: "Choose the file format", w: "dana" }, { t: "Write the export", w: "coder-1", after: 1 }, { t: "Check that an exported file opens", w: "checker-1", after: 2 }, { t: "Write the help page", w: "dana", after: 2 }] },
    "AB-20": { y: "issue", sp: "product", pr: "high", ep: "E-1", t: "Import issues from GitHub", k: "feature", s: "doing", w: "planner-1", by: "sam", x: "Copy open issues from a GitHub repository into a space.", kids: ["AB-24", "AB-21", "AB-22", "AB-23"], done: [["Open issues are copied", 1], ["People are matched to accounts", 0], ["The guide is written", 0]] },
    "AB-24": { y: "issue", sp: "product", up: "AB-20", t: "Connect to GitHub", k: "feature", s: "done", w: "coder-1", by: "planner-1", x: "Ask for permission once, and keep it safe." },
    "AB-21": { y: "issue", sp: "product", up: "AB-20", t: "Read issues from GitHub", k: "feature", s: "doing", w: "coder-1", by: "planner-1", x: "Fetch open issues with their labels and comments.", better: "Also keeps the order of the comments. The brief didn't ask for it." },
    "AB-22": { y: "issue", sp: "product", up: "AB-20", t: "Match people to accounts", k: "feature", s: "doing", w: "coder-2", by: "planner-1", touch: 1, x: "Work out which GitHub users are people here." },
    "AB-23": { y: "issue", sp: "product", up: "AB-20", t: "Write the import guide", k: "chore", s: "doing", w: "dana", by: "planner-1", x: "Explain the import in one page, with screenshots." },
    "AB-16": { y: "issue", sp: "product", ep: "E-2", t: "Clean up old attachments", k: "data", s: "you", w: "coder-2", by: "sam", x: "Find attachments that no issue uses, and remove them.", wait: "D-8" },
    "AB-14": { y: "issue", sp: "product", t: "Abandoned work stays taken", k: "feature", s: "you", w: "builder-1", by: "sam", x: "If an agent crashes, its issue stays taken forever. Return it to Ready after a while.", wait: "D-7", done: [["An abandoned issue returns to Ready", 1], ["The previous agent's notes are kept", 1], ["A late change from the old agent is refused", 0]] },
    "AB-12": { y: "issue", sp: "product", pr: "urgent", ep: "E-2", t: "Reject expired logins", k: "security", s: "you", at: "final", v: 2, rv: "sam", w: "builder-1", by: "sam", x: "A login that has expired must stop working everywhere.", wait: "D-9",
      diff: [["login/check.rs", "+18 −4", "- if token.user == user {\n+ if token.user == user && token.expires > now {"], ["tests/login.rs", "+31", "+ fn an_expired_login_is_refused_on_every_device()"]],
      rounds: [{ v: 1, w: "checker-1", at: "Review", id: "review", ok: 0, t: "Yesterday", x: ["An expired login still works on a second device"] }, { v: 2, w: "checker-1", at: "Review", id: "review", ok: 1, t: "09:41", x: [] }] },
    "AB-25": { y: "issue", sp: "product", ep: "E-2", t: "Keep drafts when the connection drops", k: "feature", s: "doing", at: "review", v: 1, rv: "checker-1", w: "coder-1", by: "sam", x: "A message that someone is writing must still be there when the connection comes back.", done: [["A draft survives a lost connection", 1], ["A draft survives a reload", 0]],
      diff: [["chat/drafts.rs", "+42 −6", "+ // Keep what was typed until the server has it.\n+ store.save(chat, &draft)?;"], ["tests/drafts.rs", "+25", "+ fn a_draft_survives_a_lost_connection()"]],
      bugs: [["A draft is lost if the page reloads while offline", "The second item on the checklist has no test"]] },
    "AB-9": { y: "issue", sp: "product", ep: "E-3", t: "Create a space", k: "feature", s: "done", w: "builder-1", by: "sam", x: "Make a new space with a name and who can join." },
    "WEB-1": { y: "issue", sp: "website", t: "Choose a domain", k: "chore", s: "done", w: "dana", x: "" },
    "WEB-2": { y: "issue", sp: "website", t: "New pricing page", k: "feature", s: "ready", w: "", x: "Show the three plans side by side." },
    "FIN-2": { y: "issue", sp: "finance", t: "Check the February invoices", k: "chore", s: "doing", w: "books-1", by: "mei", x: "Find invoices that are wrong or came twice." },
    "OPS-4": { y: "issue", sp: "operations", t: "Renew the certificate", k: "security", s: "doing", w: "omar", x: "It runs out on 28 February." },
    "OPS-5": { y: "issue", sp: "operations", t: "Test the backups", k: "chore", s: "ready", w: "", x: "Restore one backup and check that it opens." },
    "HR-1": { y: "issue", sp: "hiring", t: "Write the interview questions", k: "chore", s: "doing", w: "mei", x: "" },

    "D-7": { y: "decision", sp: "product", t: "How long before a silent agent loses its issue?", by: "builder-1", on: "AB-14", to: "sam", why: "you gave it this work", due: "Uses the first option at 14:00 if nobody answers", x: "This is the default. Each space can change it.", o: [["15 minutes", "Covers most long jobs"], ["5 minutes", "Slow tasks may lose their place"], ["60 minutes", "A crash blocks the issue for an hour"]] },
    "D-8": { y: "decision", sp: "product", t: "Delete 214 attachments that no issue uses?", by: "coder-2", on: "AB-16", to: "sam", why: "you gave it this work", due: "Waits for a person, because it's about data", x: "They take up 1.2 GB. Deleting them can't be undone.", o: [["Move them to an archive for 30 days", "Nothing is lost if one turns out to matter"], ["Delete them now", "Frees the space today"], ["Keep them", "Costs nothing to wait"]] },
    "D-9": { y: "decision", sp: "product", t: "Final review: Reject expired logins", by: "checker-1", on: "AB-12", to: "sam", why: "an automation sends security work to a person, and you lead Product", due: "Waits for you. Silence never approves it", review: 1, x: "The tests pass, and checker-1 approved version 2.", o: [["Approve it", "Its changes reach the project"], ["Send it back", "Say what has to change"]] },
    "D-10": { y: "decision", sp: "product", t: "Should an export include deleted issues?", by: "planner-1", on: "AB-19", to: "sam", why: "it thinks you know best what customers expect", from: "T-2", x: "They discussed it and still disagree, so both sides are here.", o: [["Leave them out", "People expect deleted things to be gone", "planner-1"], ["Include them, marked as deleted", "Links to them would break otherwise", "coder-1"]] },

    "T-1": { y: "talk", sp: "product", t: "GitHub users without an email", on: "AB-22", w: ["coder-2", "dana", "planner-1"], m: [["coder-2", "GitHub users often have no email. Should I match them on name, or leave them unmatched?"], ["dana", "Leave them unmatched. Two people here share a name."], ["planner-1", "Agreed. I'll add a list of unmatched users to AB-20."]] },
    "T-2": { y: "talk", sp: "product", t: "Should an export include deleted issues?", on: "AB-19", w: ["planner-1", "coder-1"], end: "Became a decision", res: "D-10", m: [["planner-1", "Leave them out. Deleted should mean gone."], ["coder-1", "I disagree. Other issues link to them, and those links would break."], ["planner-1", "A broken link is better than showing something a person removed."], ["coder-1", "We won't settle this ourselves. Let's ask."]] },
    "T-5": { y: "talk", sp: "product", t: "Who changes the importer first?", on: "AB-20", w: ["coder-1", "coder-2"], m: [["coder-1", "We both need to change the importer. I'd like to split it first so we don't clash."], ["coder-2", "Fine. Tell me when that's in and I'll start from it."]] },

    "T-6": { y: "talk", sp: "product", t: "Are these two accounts the same person?", on: "AB-22", w: ["coder-2", "checker-1"], m: [["coder-2", "Two accounts use the name Alex Reed. One has an email from the old company. Same person?"], ["checker-1", "I can't tell. They were active on the same day from different places, which points to two people."]], next: [["coder-2", "Then I'll leave both unmatched and put them on the list."], ["checker-1", "Agreed. A wrong match is harder to undo than a missing one."], ["coder-2", "That's worth writing down for the next import."]], becomes: ["A missing match is better than a wrong one", "If it isn't clear that two accounts are the same person, leave them unmatched and list them."] },

    // Artifacts. v is the versions, oldest first: who made it, when, what changed and the page. next is what its agent changes later.
    "A-1": { y: "art", sp: "product", t: "What's left of the import", by: "planner-1", on: "AB-20", x: "Every part of the import, who has it and how far it is.", v: [{ w: "planner-1", t: "09:50", x: "First version", html: agentboardPages.import() }], next: [{ x: "You can hide what's done", html: agentboardPages.import(1) }] },
    "A-2": { y: "art", sp: "product", t: "Where import errors could appear", by: "designer-1", on: "AB-21", x: "Two designs to click through before anyone builds one.", v: [{ w: "designer-1", t: "09:35", x: "First version", html: agentboardPages.errors() }] },
    "A-3": { y: "art", sp: "website", t: "Three plans, side by side", by: "designer-1", on: "WEB-2", x: "A first layout for the pricing page.", v: [{ w: "designer-1", t: "Yesterday", x: "First version", html: agentboardPages.plans() }] },

    "K-1": { y: "know", sp: "product", f: "Engineering/Testing", t: "Prepare the database before running tests", x: "Tests fail with a confusing message if the database isn't up to date. Update it first.", by: "builder-1", s: "Accepted", used: 12 },
    "K-2": { y: "know", sp: "product", f: "How we work", t: "Keep notes when work changes hands", x: "When an issue is given up, its notes stay so the next member can carry on.", by: "checker-1", s: "Accepted", used: 7 },
    "K-3": { y: "know", sp: "product", f: "Engineering/Testing", t: "Two test runs can't share a port", x: "If two agents run the tests at once, the second fails. Let the system choose a free port.", by: "builder-1", s: "Proposed", used: 0, on: "AB-14" },
    "K-5": { y: "know", sp: "product", f: "Engineering/GitHub", t: "GitHub limits how fast we can ask", x: "After about 5,000 requests in an hour, GitHub refuses more until the hour is over. Slow down before that.", by: "coder-1", s: "Accepted", used: 4 },
    "K-6": { y: "know", sp: "product", f: "Customers", t: "Customers call an issue a “ticket”", x: "Use “ticket” when writing to customers, and “issue” inside the app.", by: "dana", s: "Accepted", used: 6 },
    "K-7": { y: "know", sp: "product", f: "Engineering", t: "Name things for what they do", x: "A name should say what something does, so nobody needs to look it up.", by: "designer-1", s: "Accepted", used: 3 },
    "K-8": { y: "know", sp: "product", f: "", t: "What counts as a chore", x: "A small job that nobody outside the team would notice.", by: "sam", s: "Accepted", used: 2 },
    "K-4": { y: "know", sp: "operations", f: "Emergencies", t: "Who to call when the site is down", x: "Call omar first. If there's no answer in 10 minutes, call dana.", by: "omar", s: "Accepted", used: 2 },

    "M-1": { y: "meet", sp: "product", t: "Finish the import", when: "Now", by: "planner-1", on: "AB-20", w: ["planner-1", "coder-1", "coder-2", "dana", "sam"], you: "Invited", items: [["What has to be finished first?"], ["Who tests it?"]], m: [["planner-1", "The import and its guide are waiting on each other. What goes first?"], ["coder-1", "Matching people, I'd say. Then the import is complete."], ["dana", "Then I can't start on the guide until tomorrow."], ["planner-1", "Messages don't settle this, so let's decide it together now."], ["*"]], follow: "Test the import on a real repository",
      next: [["planner-1", "First item. The guide needs screenshots, and those need a working import. What can be ready first?"], ["coder-1", "Reading issues works now. I can finish it in an hour."], ["dana", "That's enough for the screenshots. I'll write the text in the meantime.", "Reading first, then matching, then screenshots"], ["planner-1", "Second item. Who tests it on a real repository?"], ["coder-2", "I can run it, but someone who knows the repository should check the result."], ["dana", "I'll check it.", "coder-2 runs it and dana checks the result"]] },
    "M-2": { y: "meet", sp: "product", t: "What goes in the March release?", when: "Thursday, 14:00", by: "dana", w: ["dana", "sam", "omar", "planner-1"], you: "Joined", items: [["What's certain?"], ["What can wait?"]], m: [["dana", "We have to promise a date to customers. Let's settle on Thursday what goes in."]], next: [] },
    "M-3": { y: "meet", sp: "product", t: "How to show sub-issues", when: "Yesterday", by: "planner-1", on: "AB-20", w: ["planner-1", "coder-1", "dana"], you: "", end: 1, items: [["Which design do we keep?", "One list inside the main issue"]], m: [["planner-1", "Two designs for sub-issues are being built at once."], ["*"], ["planner-1", "Which do we keep?"], ["dana", "The list. The tree is hard to read."], ["coder-1", "Fine. I'll remove the tree."], ["", "One list inside the main issue"], ["planner-1", "The meeting is over. Here are the minutes."], ["="]], next: [] } },

  folders: { product: ["Customers", "Engineering", "Engineering/GitHub", "Engineering/Testing", "How we work"], operations: ["Emergencies"] },
  // What agents looked for in a space's knowledge without finding anything: the question, who asked last, and how often.
  gaps: { product: [{ q: "How do I undo an import?", by: "coder-2", n: 3 }] },
  chats: {
    product: [
      { n: "General", for: "News and questions for the whole space", up: 1, new: 1, m: [["planner-1", "Yesterday", "Two designs for sub-issues are being built at once.", { ref: "M-3" }], ["dana", "Yesterday", "We have to promise a date to customers. Let's settle on Thursday what goes in.", { ref: "M-2" }], ["dana", "09:12", "Can we promise import and export for March?"], ["planner-1", "09:13", "Import, yes, if this stays on track. Export still needs an answer from sam.", { ref: "AB-20" }], ["coder-2", "09:44", "I need a few views on this one.", { ref: "T-1" }], ["planner-1", "09:50", "The import and its guide are waiting on each other. What goes first?", { ref: "M-1" }], ["dana", "09:55", "@sam are you happy with the list view for sub-issues?"]] },
      { n: "Engineering", for: "How things are built", up: 1, new: 3, m: [["builder-1", "09:19", "Two agents ran the tests at once and one failed. I've written down how to avoid it.", { up: "Engineer", ref: "K-3" }], ["coder-1", "09:48", "@coder-2 reading issues is nearly done. You can start from it in an hour."], ["coder-2", "09:48", "Thanks. I'll finish matching people first."], ["planner-1", "09:50", "I made a page that shows what's left of the import. You can sort it.", { ref: "A-1" }]] },
      { n: "Customers", for: "What customers tell us", up: 0, new: 0, m: [["dana", "Yesterday", "Two customers asked for export this week. Both want to keep a copy of their own data."]] }],
    website: [{ n: "General", for: "News and questions for the whole space", up: 1, new: 0, m: [["dana", "Yesterday", "The domain is sorted."]] }],
    operations: [{ n: "General", for: "News and questions for the whole space", up: 1, new: 0, m: [["omar", "Yesterday", "I'll renew the certificate this week."]] }, { n: "Alerts", for: "Anything that breaks", up: 1, new: 0, m: [["watcher-1", "08:30", "The certificate runs out on 28 February. omar has the issue.", { up: "Operations watch", ref: "OPS-4" }]] }],
    hiring: [{ n: "General", for: "News and questions for the whole space", up: 0, new: 0, m: [["mei", "Yesterday", "I'm away until Monday. The questions are nearly done."]] }] },

  // Direct messages, each between two members. Only people marked "audit" above can read ones they aren't in.
  owner: "sam",
  dms: [
    { w: ["sam", "dana"], new: 1, m: [["sam", "Yesterday", "Thanks for taking the guide. Is Friday realistic?"], ["dana", "09:40", "Yes, if I get a working import by tomorrow. I'll tell you early if it slips."]] },
    { w: ["sam", "coder-1"], new: 0, m: [["sam", "09:15", "Don't rush the import. I'd rather have it right than today."], ["coder-1", "09:16", "Understood. I'll say so if I need more time than planned."]] },
    { w: ["sam", "omar"], new: 0, m: [["omar", "Monday", "Can you send me the login for the old server?"], ["sam", "Monday", "Not here. I'll put it in the password store."]] },
    { w: ["dana", "omar"], new: 0, m: [["dana", "Yesterday", "Could the export wait until the certificate is done?"], ["omar", "Yesterday", "Yes. Give me until Wednesday."]] },
    { w: ["dana", "planner-1"], new: 0, m: [["planner-1", "09:10", "Could you write the import guide? It's one page with screenshots."], ["dana", "09:11", "Happy to. I need a working import first."]] },
    { w: ["omar", "watcher-1"], new: 0, m: [["omar", "Yesterday", "Tell me 30 days before a certificate runs out, not 7."], ["watcher-1", "Yesterday", "I'll remember that."]] },
    { w: ["sam", "planner-1"], new: 0, m: [["sam", "09:30", "The import keeps failing for big repositories."], ["planner-1", "09:30", "Does it fail at once, or partway through?"], ["sam", "09:32", "Partway, after about 5,000 issues."], ["planner-1", "09:32", "That sounds like GitHub's hourly limit. I'd make two tickets.", { prop: 0 }]] }],
  // Every time someone read a conversation they weren't in: when, who, which one, why, and whether its members were told.
  audits: [["Tuesday, 11:20", "mei", 2, "Checking whether a password was shared", 1]],

  // Everything that happened: time, who, what, and the message if there was one.
  log: [
    ["Yesterday", "planner-1", "Called the meeting [[M-3]] about [[AB-20]]"], ["Yesterday", "planner-1", "Drafted a plan for [[AB-19]]"], ["Yesterday", "coder-1", "Finished [[AB-24]]"],
    ["08:30", "watcher-1", "Told Alerts about [[OPS-4]]"], ["08:52", "sam", "Gave [[AB-20]] to [[planner-1]]", "A customer is waiting for this. Ask me if the scope grows."], ["08:58", "planner-1", "Delegated [[AB-21]] to [[coder-1]]"], ["09:08", "planner-1", "Delegated [[AB-22]] to [[coder-2]]"], ["09:10", "planner-1", "Asked [[dana]] to write [[AB-23]]"],
    ["09:19", "builder-1", "Proposed [[K-3]] from [[AB-14]]"], ["09:20", "builder-1", "Asked [[D-7]] on [[AB-14]]"], ["09:31", "planner-1", "Wrote on [[AB-20]]", "Reading issues goes first, because matching people and the guide both need it."], ["09:35", "designer-1", "Published [[A-2]] for [[AB-21]]"], ["09:36", "coder-2", "Asked [[D-8]] on [[AB-16]]"], ["09:40", "coder-1", "Handed in [[AB-25]]"], ["09:41", "checker-1", "Approved version 2 of [[AB-12]], and an automation asked [[D-9]]"], ["09:43", "coder-2", "Delegated a check of [[AB-22]] to [[checker-1]]"],
    ["09:44", "coder-2", "Started the discussion [[T-1]] about [[AB-22]]"], ["09:48", "planner-1", "Turned [[T-2|a discussion]] into [[D-10|a decision]] on [[AB-19]]"], ["09:49", "coder-1", "Started the discussion [[T-5]] about [[AB-20]]"], ["09:50", "planner-1", "Published [[A-1]] for [[AB-20]]"], ["09:51", "checker-1", "Opened version 1 of [[A-1]]"], ["09:52", "coder-1", "Improved on the brief for [[AB-21]] and told [[planner-1]]", "I kept the order of the comments too. It took two minutes, and nothing else changes."], ["09:54", "planner-1", "Called the meeting [[M-1]] about [[AB-20]]"], ["09:57", "coder-2", "Started the discussion [[T-6]] about [[AB-22]]"]],
  next: { E: 4, AB: 26, WEB: 3, OPS: 6, HR: 2, FIN: 3, D: 11, T: 7, M: 4, K: 9, A: 4 }
});
