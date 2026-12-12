# Generates the slide deck "Societas: owning equipment together" into project/:
# deck.json (index), deck.css (shared styles) and one HTML file per slide.
#   python3 talk/gen.py
import json,os
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'project')
os.makedirs(R+'/slides',exist_ok=True)
order=[];S={}
def slide(id,cls,body,notes):
    order.append(id)
    S[id]=f'<section id="{id}" class="{cls}" data-transition="fade">\n{body.strip()}\n<aside>{notes}</aside>\n</section>\n'
A='<span class="alice">Alice</span>';B='<span class="bob">Bob</span>';C='<span class="carol">Carol</span>';D='<span class="dave">Dave</span>'
N=[0]
def tx(rows):
    """rows: (how many transactions, from, call, what it does); numbered in order across the deck."""
    h='<table class="tx"><tr><th style="width:11%">No.</th><th style="width:10%">From</th><th style="width:19%">Call</th><th style="width:60%">What it does</th></tr>'
    for k,w,c,d in rows:
        a=N[0]+1;N[0]+=k
        n=str(a) if k==1 else (f'{a}, {a+1}' if k==2 else f'{a} to {N[0]}')
        h+=f'<tr><td>{n}</td><td>{w}</td><td><b>{c}</b></td><td>{d}</td></tr>'
    return h+'</table>'
def span(k):
    """'14 to 29' for the next k transactions, without consuming them."""
    return f'{N[0]+1} to {N[0]+k}'
def cards(items,cls='cards'):
    return f'<div class="{cls}">'+''.join(f'<div class="card"><p class="kicker">{k}</p><p class="ctxt">{t}</p></div>' for k,t in items)+'</div>'
def flow(items):
    return '<div class="flow">'+''.join(f'<div class="step"><p class="num">{i:02d}</p><h3 class="sh">{h}</h3><p class="stxt">{t}</p></div>' for i,(h,t) in enumerate(items,1))+'</div>'
def tbl(head,widths,rows,cls='tx'):
    h=f'<table class="{cls}"><tr>'+''.join(f'<th style="width:{w}%">{x}</th>' for x,w in zip(head,widths))+'</tr>'
    for r in rows:h+='<tr>'+''.join(f'<td>{x}</td>' for x in r)+'</tr>'
    return h+'</table>'
WORD={'for':'In favour','veto':'Veto','ok':'Working','broken':'Broken'}
# The letters of the run, in the order they were relayed, each with the number of the transaction
# that carried it (the two reverted transactions carried a letter that was then sent again).
ROOT=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_tx=json.load(open(ROOT+'/transactions/txs.json'))['txs']
LETTERS=[]
for l in json.load(open(ROOT+'/letters/index.json')):
    n=next(i for i,t in enumerate(_tx,1) if not t['failed'] and l['envelope'][2:] in t['input'])
    LETTERS.append((n,l['name'].split('-')[1].capitalize(),l['name'].split('-')[2]))
def letters(first,abouts):
    """One card per letter, from letter number `first`; abouts gives each card's second line."""
    h='<div class="lcs">'
    for k,about in enumerate(abouts):
        n,who,st=LETTERS[first-1+k]
        h+=f'<div class="lc {st}"><p class="lcw">{WORD[st]}</p><div class="lct"><p class="lc1">No. {n} · {who}</p><p class="lc2">{about}</p></div></div>'
    return h+'</div>'

slide('cover','cover','''
<p class="kicker">A SOCIETY FOR OWNING EQUIPMENT TOGETHER, FOR SOUSPLI</p>
<h1 class="display">Societas</h1>
<p class="lede center">A group buys a machine, keeps it in one member’s hands, and shares what it makes.</p>
<p class="meta">Experimental · Sepolia testnet · December 2026</p>
''','Societas is a small experiment, and a sibling of Suiiuris. A group pools money to buy something physical, runs it, and splits what comes of it. The money and the rules are in contracts, and every vote is a Souspli letter. Everything shown here ran on the Sepolia testnet. Nothing of value is at stake.')

slide('things','','''
<h2 class="title">Things too dear to own alone</h2>
'''+cards([('A SERVER','A machine with enough memory to run language models in private. The members split its hours.'),('A BREWING KIT','Kettle, fermenters and a bottling line. The members split the bottles, or sell them.'),('OVENS, FREEZERS, A CNC MACHINE','Equipment that earns its keep only when several people use it.')])+'''
<p class="caption">In each case what is owned is a physical thing. It has to be somewhere, in somebody’s care, and it costs money to run.</p>
''','Three examples of the same situation. One person cannot justify the purchase; five or ten can. The common thread is that the thing is physical. It lives at one address, one person has the key, and somebody pays for the electricity and the malt.')

slide('questions','','''
<h2 class="title">What such a group has to settle</h2>
<div class="cards four">
<div class="card"><p class="num">1</p><h3 class="sh">Who owns how much</h3><p class="ctxt">People put in different amounts.</p></div>
<div class="card"><p class="num">2</p><h3 class="sh">Who keeps it</h3><p class="ctxt">And what happens if it breaks or goes missing.</p></div>
<div class="card"><p class="num">3</p><h3 class="sh">Who gets what</h3><p class="ctxt">Hours, bottles, or the money from selling them.</p></div>
<div class="card"><p class="num">4</p><h3 class="sh">Who pays to run it</h3><p class="ctxt">Supplies, power, repairs.</p></div>
</div>
<p class="caption">Societas answers each with a rule in a contract, and leaves every judgement to the members’ letters.</p>
''','Four questions come up in any shared purchase. Ownership, custody, the split, and running costs. The rest of this talk is the answer Societas gives to each, and then a full run on a testnet with a brewing group.')

slide('answers','','''
<h2 class="title">From money to beer</h2>
'''+flow([('Fund','Members buy shares in a round. When it is met, the money is the society’s capital.'),('Buy','By letter, the members release capital to one of them, who buys the equipment.'),('Keep','A custodian posts a bond. Other members check the equipment each period.'),('Run','The operator declares each period’s output. Units are allotted by share.'),('Split','Members use their units or sell them. A fee per unit pays the running costs.')])+'''
<p class="caption">Shares decide everything that is divided: votes, units, proceeds and the bill when the fund runs short.</p>
''','The whole life of a society in five steps. Shares are bought in a funding round. Capital buys the equipment. A custodian holds it under bond. An operator declares what it produced, and that output is divided by share. A fee on each unit keeps the thing running.')

slide('protocol','divider','''
<x-shape kind="ellipse" class="moon"></x-shape>
<h2 class="title">The protocol</h2>
<p class="lede center">Shares, custody, units, and a fund for running costs.</p>
''','Four parts, one for each of the questions.')

slide('shares','','''
<h2 class="title">Shares and funding rounds</h2>
<div class="two">
<ul class="pts">
<li>A round has a target, a share price and a deadline.</li>
<li>Members subscribe and pay. If the target is met, shares are issued. If not, everyone is refunded.</li>
<li>Shares move only between admitted members.</li>
<li>Every balance is recorded by block, so shares moved after a vote opens cannot vote again.</li>
</ul>
<div class="card">
<p class="kicker">THE BREWING GROUP</p>
<p class="ctxt"><b>30 shares at 100 USDT.</b> Alice takes 15, Bob 10 and Carol 5.</p>
<p class="ctxt gap">The 3,000 USDT is capital. It can be spent only by a decision of the members.</p>
</div>
</div>
''','Ownership is by contribution. A funding round either reaches its target, in which case shares are issued at a fixed price, or it fails and the money goes back. Shares are a ledger inside the contract, not a token, and they can only be held by members. The ledger keeps history, which is what makes share-weighted voting safe.')

slide('custody','','''
<h2 class="title">Custody: a bond and a regular check</h2>
<div class="two">
<ul class="pts">
<li>The custodian posts a bond: a tenth of what the equipment cost.</li>
<li>Each period, two other members must say it is there and working.</li>
<li>They say so with a letter. The custodian’s own word does not count.</li>
<li>If two say it is broken or missing, or nobody checks, the members may take the bond and move the equipment.</li>
</ul>
<div class="letter">
<p class="lkick">LETTER · WORKS-ATTEST</p>
<p class="lword">@ATTEST_WORD@</p>
<p class="lrow">asset 1</p>
<p class="lrow">check @ATTEST_PERIOD@</p>
<p class="lrow">society @SOCIETY_SHORT@</p>
<p class="lsig">Signed by Alice, 12 December 2026</p>
</div>
</div>
<p class="caption">The chain cannot see a fermenter. It can only hold the bond and count the letters.</p>
''','Custody is the part with no clean answer, because a contract cannot see a machine. So there are two things. The custodian has money at stake, and the other members report on the equipment at regular intervals with signed letters. A bad report, or silence, opens the way to slashing the bond. The card on the right is a real letter from the run.')

slide('units','','''
<h2 class="title">Periods and units</h2>
<div class="two">
<ul class="pts">
<li>The operator declares a period’s output in the society’s own unit: a bottle, a loaf, an hour.</li>
<li>Units are allotted by share. A member may use them, give them away, or release them for sale.</li>
<li>Using a unit costs a small fee, which goes to the operating fund.</li>
<li>Anyone may buy released units. The fee goes to the fund and the rest to the members who released them.</li>
</ul>
<div class="card">
<p class="kicker">THE FIRST BREW</p>
<p class="ctxt"><b>60 bottles.</b> 1 USDT each to members, 3 USDT to outsiders.</p>
<p class="ctxt gap">Alice is allotted 30, Bob 20 and Carol 10. An outsider who buys ten pays 30: ten to the fund, twenty to the sellers.</p>
</div>
</div>
<p class="caption">A unit is a promise the operator keeps off chain. The contract records who is owed what.</p>
''','This is how the produce is split without the contract knowing what the produce is. The operator says how many units there are and what they cost. Each member gets units in proportion to shares and chooses what to do with them. Selling is built in: a member who does not want beer leaves it for sale and is paid when somebody buys it.')

slide('costs','','''
<h2 class="title">Running costs</h2>
'''+cards([('THE OPERATING FUND','The fee on every unit used or sold collects here. It is separate from capital.'),('EXPENSES','A member who paid for supplies claims the amount with a receipt. The members pay it by decision.'),('ASSESSMENTS','If the fund is short, the members levy so much per share. An unpaid levy comes out of that member’s proceeds.')])+'''
<p class="caption">A member who stays in arrears cannot claim units, and after a grace period loses shares to cover the debt.</p>
''','Running costs are paid first by the people who use the equipment, through the unit fee. Expenses come out of that fund, each one approved by the members. When the fund is not enough, the owners are assessed in proportion to their shares, and there are consequences for not paying.')

slide('decisions','','''
<h2 class="title">How the society decides</h2>
<div class="cards">
<div class="card"><p class="num">1</p><h3 class="sh">A majority of shares</h3><p class="ctxt">Letters in favour from more than half of all shares carry a decision at once.</p></div>
<div class="card"><p class="num">2</p><h3 class="sh">The committee</h3><p class="ctxt">Two of three committee letters pass a decision. It then waits out a veto window.</p></div>
<div class="card"><p class="num">3</p><h3 class="sh">The veto</h3><p class="ctxt">Two or more members holding a fifth of the shares can stop what the committee passed.</p></div>
</div>
<p class="caption">Before any shares exist only the committee can act. That is how the first members are admitted and the first round opened.</p>
''','Votes are weighed by shares, with one exception. The veto also needs two heads, so that it protects small holders from the committee without handing a veto to one large holder. A majority of shares can decide anything immediately, including over a veto.')

slide('letters','','''
<h2 class="title">Letters are the votes</h2>
<div class="two">
<ul class="pts">
<li>A vote is a Souspli letter, signed with the member’s Ethereum key.</li>
<li>It names the chain, the society, the decision and a stance: for or veto.</li>
<li>Anyone may relay it, so voters need no gas.</li>
<li>The Assembly checks the signature and weighs it by the shares its author held when the decision opened.</li>
</ul>
<div class="letter">
<p class="lkick">LETTER · SOCIETAS-VOICE</p>
<p class="lword">Veto</p>
<p class="lrow">decision @VETO_SUBJECT@</p>
<p class="lrow">society @SOCIETY_SHORT@</p>
<p class="lrow">chain 11155111</p>
<p class="lsig">Signed by Bob, 12 December 2026</p>
</div>
</div>
<p class="caption">An equipment check is the same kind of letter, of a second type. Neither can be replayed elsewhere or relabelled.</p>
''','This is the link to Souspli, unchanged from Suiiuris. A vote is an ordinary letter. The contract verifies the same signature the Souspli app verifies, and rebuilds the letter’s manifest to check what was signed. The card is a real letter from the run: Bob’s veto of an expense.')

slide('contracts','','''
<h2 class="title">The contracts</h2>
'''+cards([('PARTNERSHIP','Members, shares, funding rounds, capital, assessments and the split of proceeds.'),('WORKSHOP','Equipment, custody and bonds, checks, units, sales, the operating fund and expenses.'),('ASSEMBLY','The decisions: counts letters by share, applies vetoes, executes.'),('SOCIETYTIMELOCK','A one-day delay in front of every administrative action.'),('ADMIN SAFE','Schedules and executes administrative actions. Can pause at once.'),('SOUSPLILETTER','A library that verifies a Souspli letter on chain.')],'cards six')+'''
<p class="caption">The Partnership, the Workshop and the Assembly are upgradeable, each behind its own proxy.</p>
''','Six pieces. The Partnership is who owns what. The Workshop is the equipment and everything that happens around it. The Assembly is the voting. The timelock and the Safe are the administration, and the letter library is what lets Solidity read a Souspli letter.')

slide('control','','''
<h2 class="title">Who can change what</h2>
<div class="chain">
<div class="card link"><p class="kicker">ADMIN SAFE</p><p class="ctxt">Schedules an action.</p></div>
<x-shape kind="arrow-right" class="arr"></x-shape>
<div class="card link"><p class="kicker">TIMELOCK</p><p class="ctxt">Holds it for one day.</p></div>
<x-shape kind="arrow-right" class="arr"></x-shape>
<div class="card link"><p class="kicker">THE THREE CONTRACTS</p><p class="ctxt">Upgrades, parameters, allowed letter types, unpausing.</p></div>
</div>
<ul class="pts top">
<li>Members can cancel a scheduled action with veto letters.</li>
<li>Pausing is immediate. Unpausing waits the day.</li>
<li>No plain key holds any role: the Safe itself created every contract.</li>
</ul>
''','Administration is as in Suiiuris. A Safe proposes, a timelock delays, and only then does anything change. The members’ veto reaches the timelock too. The deployer key was only ever an owner of the Safe.')

slide('sepolia','divider','''
<x-shape kind="ellipse" class="moon"></x-shape>
<h2 class="title">On Sepolia</h2>
<p class="lede center">@TXCOUNT@ transactions in @MINUTES@ minutes on 12 December 2026. Two ran out of gas and were sent again.</p>
''','The rest of the talk walks through every transaction of the test run, in order. Alice, Bob and Carol are three throwaway test accounts who start a brewing group. They are also the committee, with a threshold of two. Dave is an outsider who buys beer.')

slide('setup','','''
<h2 class="title">Setting up: transactions '''+span(13)+'''</h2>
'''+tx([(1,'Deployer','createProxyWithNonce','Creates the admin Safe, with one owner'),(1,'Deployer','execTransaction','The Safe creates the timelock and the Partnership implementation'),(1,'Deployer','execTransaction','The Safe creates the Workshop and Assembly implementations'),(1,'Deployer','execTransaction','The Safe creates the Partnership and Workshop proxies'),(1,'Deployer','execTransaction','The Safe creates the Assembly proxy'),(8,'Deployer','transfers and mint','Gas money and 2,000 test USDT each for '+A+', '+B+', '+C+' and '+D)])+'''
<p class="caption">The deployer key only signs as owner of the Safe. It holds no role in any contract.</p>
''','Deployment and funding are the unremarkable part. One transaction makes the Safe, four Safe transactions create the contracts, and eight more give the four test accounts gas money and test USDT from Aave’s faucet.')

slide('founding','','''
<h2 class="title">Founding: '''+span(16)+'''</h2>
'''+tx([(3,A,'propose','Opens three decisions: admit Alice, admit Bob, admit Carol'),(1,A,'propose','Opens a fourth: a round of 3,000 USDT in shares of 100, for a brewing kit'),(8,A,'submitLetters','For each decision, relays her own letter in favour and then Bob’s: two of three committee members'),(4,B,'execute','Ten minutes later, with no veto, the four decisions take effect')])+letters(1,['Admit Alice']*2+['Admit Bob']*2+['Admit Carol']*2+['Open the round']*2)+'''
<p class="caption">No shares exist yet, so the committee decides alone and has to wait out the veto window.</p>
''','A society starts with nothing but a committee. With no shares there is nobody to weigh, so the committee’s two letters pass each decision, and each waits out the veto window, which is ten minutes on this deployment. The four decisions were proposed together so that they wait together.')

slide('round','','''
<h2 class="title">The round is met: '''+span(6)+'''</h2>
'''+tx([(3,A+', '+B+', '+C,'approve','Each lets the Partnership draw their USDT'),(1,A,'subscribe','15 shares: pays 1,500 USDT, held in escrow'),(1,B,'subscribe','10 shares: pays 1,000 USDT'),(1,C,'subscribe','5 shares: pays 500 USDT. The target is met, and all 30 shares are issued')])+'''
<ul class="pts top">
<li>Until the last subscription nobody holds a share and anyone could still be refunded.</li>
<li>The society now has 3,000 USDT of capital.</li>
</ul>
<p class="caption">From here on, decisions are weighed by shares: Alice 15, Bob 10, Carol 5.</p>
''','The three members subscribe. Shares are issued only at the moment the target is reached, in Carol’s transaction. The escrow becomes capital, and the society now has owners with unequal weight.')

slide('purchase','','''
<h2 class="title">Buying the kit: '''+span(7)+'''</h2>
'''+tx([(1,A,'propose','Opens a decision: release 2,000 USDT to Bob to buy the kit'),(2,A,'submitLetters','Relays her letter and Bob’s: 25 of 30 shares, executed at once. Bob’s shares are locked'),(1,B,'collect','Withdraws the 2,000 USDT'),(1,B,'recordPurchase','Files the hash of his receipt from the supplier'),(2,A,'submitAttestations','Relays her own letter and then Carol’s: the kit is there and working. Bob’s shares are unlocked')])+letters(9,['Buy the kit']*2+['The kit arrived']*2)+'''
<p class="caption">The buyer holds the society’s money before anything arrives. His locked shares are the security.</p>
''','The first weighted decision. Alice and Bob hold 25 of the 30 shares, so their two letters are a majority and the purchase executes immediately. Bob takes the money and buys the kit off chain. His shares stay locked until two other members sign letters saying the kit exists. These are the first letters of the second type.')

slide('custody-run','','''
<h2 class="title">Custody and the operator: '''+span(8)+'''</h2>
'''+tx([(1,A,'propose','Opens a decision: Bob is to keep the kit'),(2,A,'submitLetters','Relays her letter and Carol’s: 20 of 30 shares, executed'),(1,B,'approve','Lets the Workshop draw his USDT'),(1,B,'acceptCustody','Posts a bond of 200 USDT, a tenth of the cost, and becomes custodian'),(1,A,'propose','Opens a decision: Bob is to be the operator'),(2,A,'submitLetters','Relays her letter and Carol’s: executed')])+letters(13,['Bob keeps the kit']*2+['Bob operates']*2)+'''
<p class="caption">Custodian and operator are separate offices. Here one member holds both.</p>
''','Two decisions. One names Bob the custodian, and he accepts by posting the bond. The other names him operator, the member who declares output. Alice and Carol carry both with 20 of 30 shares; Bob did not need to vote on his own appointment.')

slide('brew','','''
<h2 class="title">The first brew: '''+span(7)+'''</h2>
'''+tx([(1,B,'declareOutput','Period 1: 60 bottles, 1 USDT to use, 3 USDT to buy'),(3,A+', '+C+', '+D,'approve','Each lets the Workshop draw their USDT'),(1,A,'claimUnits','Claims 30 bottles for her 15 shares'),(1,B,'claimUnits','Claims 20 bottles'),(1,C,'claimUnits','Claims 10 bottles')])+'''
<ul class="pts top">
<li>The allotment uses the shares held in the block before the declaration.</li>
<li>Bottles not claimed within the claim window would be sold for the society.</li>
</ul>
<p class="caption">Sixty bottles, thirty shares: two bottles a share.</p>
''','Bob declares the first period’s output, with a hash of his brew log. Each member claims an allotment in proportion to shares. Nothing has been paid yet: a claimed unit is only an entitlement.')

slide('bottles','','''
<h2 class="title">Using, giving and selling: '''+span(10)+'''</h2>
'''+tx([(1,A,'use','Takes 12 bottles and pays 12 USDT into the operating fund'),(1,A,'transferUnits','Gives 6 bottles to Carol'),(1,A,'release','Leaves her other 12 for sale'),(1,B,'use','Takes his 20 bottles and pays 20 USDT'),(1,C,'use','Takes the 6 she was given and pays 6 USDT'),(1,C,'release','Leaves her own 10 for sale'),(1,D,'buy','Buys 10 bottles for 30 USDT: 10 to the fund, 20 to the sellers'),(1,D,'redeem','Picks up his 10 bottles'),(2,A,'settleSale','Credits the sellers: 10.91 USDT to Alice and 9.09 to Carol')])+'''
<p class="caption">Sale money is shared by bottles released, 12 to 10, whichever bottles the buyer is handed.</p>
''','Every way a unit can go. Alice uses some, gives some away and puts the rest up for sale. Carol sells her own allotment and drinks Alice’s gift. Dave is not a member; he buys ten at the outside price. One dollar of each bottle is the fee, and the rest is shared between the two members who had bottles on sale. The operating fund now holds 48 USDT.')

slide('expenses','','''
<h2 class="title">An expense paid, an expense vetoed: '''+span(10)+'''</h2>
'''+tx([(1,B,'claimExpense','Expense 1: 40 USDT for malt, hops and yeast, with the hash of a receipt'),(1,A,'propose','Opens a decision: pay expense 1'),(1,A,'submitLetters','Relays her own letter in favour'),(1,A,'submitLetters','Carol’s letter. Ran out of gas and reverted. Nothing changed'),(1,A,'submitLetters','Carol’s letter again: executed. Bob is credited 40 USDT from the fund'),(1,C,'claimExpense','Expense 2: 30 USDT for a sofa'),(2,C,'propose, submitLetters','Opens a decision to pay expense 2, and relays her own letter in favour'),(2,A,'submitLetters','Relays her veto, then Bob’s: 25 of 30 shares against, from two members. Vetoed')])+letters(17,['Pay expense 1']*2+['Pay expense 2']*3)+'''
<p class="caption">The sofa stays unpaid. A vetoed decision is closed for good.</p>
''','Running costs in practice. Bob’s claim for ingredients is approved by Alice and Carol and paid from the operating fund. Carol’s claim for a sofa gets her own vote and two vetoes. The veto needs two members and a fifth of the shares; Alice and Bob are two members with five sixths.')

slide('assessment','','''
<h2 class="title">An assessment, and money to share: '''+span(14)+'''</h2>
'''+tx([(1,A,'propose','Opens a decision: assess 1 USDT a share, due in a day'),(2,A,'submitLetters','Relays her letter and Bob’s: executed. Alice owes 15, Bob 10, Carol 5'),(2,A+', '+B,'payAssessments','Each pays what they owe into the operating fund'),(2,D,'approve, payIn','Pays the society 60 USDT to hire the kit for a day: 30, 20 and 10 by share'),(1,A,'collect','Ran out of gas and reverted. Nothing changed'),(3,A+', '+B+', '+C,'collect','Proceeds from the Partnership. Carol’s unpaid 5 is taken out of her 10'),(3,A+', '+B+', '+C,'collect','Credits from the Workshop: sale money, and Bob’s expense')])+letters(22,['Assess 1 a share']*2)+'''
<p class="caption">An assessment cannot be dodged by waiting: it is netted from whatever the society next owes that member.</p>
''','The fund holds 8 USDT after the expense, which will not buy the next batch, so the members assess themselves. Alice and Bob pay. Carol does not, and when hire money arrives and she collects her share, the contract takes her assessment out of it and sends it to the fund. Dave’s hire payment is money not tied to units, so it is simply split by share.')

slide('slash','','''
<h2 class="title">A failed check: '''+span(9)+'''</h2>
'''+tx([(2,A,'submitAttestations','In the next period, relays her own letter and Carol’s: a fermenter is cracked. The kit is flagged'),(1,A,'propose','Opens a decision: take 150 USDT of Bob’s bond into capital'),(2,A,'submitLetters','Relays her letter and Carol’s: 20 of 30 shares, executed'),(1,A,'propose','Opens a decision: Carol is to keep the kit'),(2,A,'submitLetters','Relays her letter and Carol’s: executed'),(1,C,'acceptCustody','Posts her own bond of 200 USDT. The flag is cleared')])+letters(24,['The kit, next check']*2+['Slash 150 of bond']*2+['Carol keeps the kit']*2)+'''
<p class="caption">A bond can be slashed only after two members report against the equipment, or after a period with no report at all.</p>
''','At the next check Alice and Carol sign letters saying the kit is broken, and that flags it. Only then can the members slash. They take 150 of Bob’s 200 into capital and move the kit to Carol, who posts her own bond. Alice and Carol hold 20 of 30 shares, so Bob cannot block any of it.')

slide('takeover','','''
<h2 class="title">Carol takes over: '''+span(7)+'''</h2>
'''+tx([(1,A,'propose','Opens a decision: Carol is to be the operator'),(2,A,'submitLetters','Relays her letter and Carol’s: executed'),(1,A,'propose','Opens a decision: return the remaining 50 USDT of Bob’s bond'),(2,A,'submitLetters','Relays her letter and Carol’s: executed. Bob is credited 50 USDT'),(1,B,'collect','Withdraws the 50 USDT. This is the last transaction')])+letters(30,['Carol operates']*2+['Return Bob’s 50']*2)+'''
<ul class="pts top">
<li>A former custodian’s bond is returned by decision, or by itself once the next custodian has passed a check.</li>
</ul>
<p class="caption">The kit, the bond and the operator’s office have all changed hands without anyone’s key but the members’ own.</p>
''','Two more decisions finish the handover. Carol becomes the operator, and what is left of Bob’s bond goes back to him. He collects it in the last transaction of the run.')

slide('outcome','','''
<h2 class="title">Where it ended</h2>
'''+tbl(['','Shares','Paid for shares','Bottles','Fees and levy','Sales and hire','Wallet'],[14,11,17,12,16,16,14],[
(A,'15','1,500','12','27','40.91','513.91'),(B,'10','1,000','20','30','20','2,880'),(C,'5','500','6','11','19.09','1,308.09'),(D,'none','','10','','','1,910')],'tx sum')+'''
<ul class="pts top">
<li>Everyone began with 2,000 test USDT. Bob’s wallet includes the 2,000 for the kit and the 40 for malt, less 150 of bond.</li>
<li>The society holds 1,150 USDT of capital and 38 in the operating fund. Carol’s 200 bond is held against the kit.</li>
</ul>
<p class="caption">All figures are in USDT, read from the chain after the last transaction.</p>
''','The books balance. Alice put in most and got most of the sale and hire money. Bob bought the kit with the society’s money, was repaid his expense, and lost 150 of his bond. Carol now holds the kit, with her own bond at stake. Capital grew by the slashed 150.')

slide('limits','','''
<h2 class="title">What is not real yet</h2>
'''+cards([('THE EQUIPMENT','No kit exists. The chain only ever sees letters about it, and a bond worth a tenth of it.'),('PLACEHOLDERS','Receipts, brew logs and descriptions were hashes of test phrases. Votes and checks are real letters.'),('UNITS','A bottle is a promise the operator keeps off chain. A dishonest operator can only be replaced.'),('LARGE HOLDERS','More than half of the shares decides anything at once. Here two members always could.'),('THE SAFE','The admin Safe has one owner. It needs real signers before anything else.'),('AUDIT','None. The code is experimental and stays on a testnet.')],'cards six')+'''
''','Six honest limits. The deepest is the first: the contract is a ledger about a physical thing it cannot observe, and the bond covers only a fraction of the thing’s worth. The rest are the usual ones for an experiment of this kind.')

slide('close','cover','''
<p class="kicker">EVERY VOTE AND EVERY CHECK IN THIS RUN IS A LETTER YOU CAN OPEN</p>
<h1 class="display">Read the letters</h1>
<p class="lede center">github.com/gearcat0/societas · souspli.org</p>
<p class="meta">The @LETTERS@ letters are in the repository’s letters folder.</p>
''','The contracts, the design document and the letters from this run are in the repository. Each letter opens in Souspli and verifies there, with the same signature the chain accepted.')

# Facts of the Sepolia run, filled in from the chain.
RUN={'TXCOUNT':'107','MINUTES':'52','LETTERS':'33','ATTEST_WORD':'There and working','ATTEST_PERIOD':'1996753','SOCIETY_SHORT':'0x5c2c3695…1dc2e2','VETO_SUBJECT':'6f541526…a6bc40f6'}
for k,v in list(S.items()):
    for a,b in RUN.items():v=v.replace('@'+a+'@',b)
    S[k]=v
assert N[0]==int(RUN['TXCOUNT']),N[0]

css='''body { font-family: 'Figtree', Arial, sans-serif; color: #201e1d; }
section { padding: 128px; background: #f5ead8; color: #201e1d; display: flex; flex-direction: column; }
.title { font-family: 'Caprasimo', Georgia, serif; font-weight: 400; font-size: 64px; line-height: 1.14; margin: 0 0 44px; color: #201e1d; }
.display { font-family: 'Caprasimo', Georgia, serif; font-weight: 400; font-size: 120px; line-height: 1.05; margin: 0; }
.lede { font-size: 40px; line-height: 1.35; margin: 0; }
.center { text-align: center; width: 1200px; }
.kicker { font-size: 24px; font-weight: 600; letter-spacing: 1.5px; color: #8c491a; margin: 0 0 12px; }
.meta { font-size: 24px; color: #6b6259; margin: 0; }
.caption { margin-top: auto; font-size: 24px; line-height: 1.4; color: #8c491a; }
.cover { background: #ebddc5; justify-content: center; align-items: center; text-align: center; gap: 36px; }
.divider { background: #3d472b; color: #f5ead8; justify-content: center; align-items: center; text-align: center; gap: 30px; }
.divider .title { color: #f5ead8; margin: 0; }
.divider .lede { color: #dfe5cf; }
.moon { position: absolute; left: 1192px; top: 352px; width: 600px; height: 600px; background: #56633f; }
.cards { display: grid; grid-template-columns: 1fr 1fr 1fr; gap: 32px; }
.six { gap: 28px; }
.card { background: #ebddc5; border-radius: 16px; padding: 32px; }
.ctxt { font-size: 30px; line-height: 1.38; margin: 0; }
.gap { margin-top: 20px; }
.num { font-family: 'Caprasimo', Georgia, serif; font-size: 64px; line-height: 1; color: #c67139; margin: 0 0 16px; }
.sh { font-size: 30px; font-weight: 600; line-height: 1.25; margin: 0 0 10px; }
.two { display: grid; grid-template-columns: 1fr 1fr; gap: 64px; align-items: start; }
.pts { font-size: 30px; line-height: 1.4; margin: 0; padding-left: 36px; }
.pts li { margin-bottom: 18px; }
.top { margin-top: 44px; }
.flow { display: grid; grid-template-columns: 1fr 1fr 1fr 1fr 1fr; gap: 24px; }
.step { background: #ebddc5; border-radius: 16px; padding: 28px; }
.stxt { font-size: 24px; line-height: 1.4; margin: 0; }
.tx { width: 100%; font-size: 24px; color: #201e1d; }
.tx th { color: #8c491a; font-weight: 600; text-align: left; }
.sum { font-size: 30px; }
.alice { color: #8c491a; font-weight: 600; }
.bob { color: #2c5a85; font-weight: 600; }
.carol { color: #4d5a36; font-weight: 600; }
.letter { background: #3d472b; border-radius: 16px; padding: 36px 40px; }
.lkick { font-size: 24px; font-weight: 600; letter-spacing: 1.5px; color: #dfe5cf; margin: 0 0 8px; }
.lword { font-family: 'Caprasimo', Georgia, serif; font-size: 64px; line-height: 1.1; color: #f6a06b; margin: 0 0 20px; }
.lrow { font-size: 24px; line-height: 1.5; color: #f5ead8; margin: 0; }
.lsig { font-size: 24px; color: #dfe5cf; margin: 20px 0 0; }
.bands { display: grid; grid-template-columns: 1fr 1fr; gap: 0; border-radius: 16px; overflow: hidden; }
.band { padding: 32px 40px; }
.idle { background: #ebddc5; }
.aave { background: #3d472b; }
.bnum { font-family: 'Caprasimo', Georgia, serif; font-size: 64px; line-height: 1.1; margin: 0 0 6px; color: #c67139; }
.aave .bnum { color: #f6a06b; }
.btxt { font-size: 30px; margin: 0; }
.lite { color: #f5ead8; }
.chain { display: flex; flex-direction: row; align-items: center; gap: 28px; }
.link { flex: 1; }
.arr { width: 72px; height: 40px; background: #c67139; }
'''

css+='''.four { grid-template-columns: 1fr 1fr 1fr 1fr; gap: 28px; }
.dave { color: #6b6259; font-weight: 600; }
.lcs { display: grid; grid-template-columns: 1fr 1fr 1fr 1fr; gap: 16px; margin-top: 24px; }
.lc { display: flex; flex-direction: row; align-items: center; gap: 20px; border-radius: 16px; padding: 12px 20px; background: #3d472b; }
.lc.veto, .lc.broken { background: #643312; }
.lcw { font-family: 'Caprasimo', Georgia, serif; font-size: 30px; line-height: 1.1; color: #f6a06b; margin: 0; white-space: nowrap; }
.lc1 { font-size: 24px; line-height: 1.35; color: #f5ead8; margin: 0; white-space: nowrap; }
.lc2 { font-size: 24px; line-height: 1.35; color: #dfe5cf; margin: 0; white-space: nowrap; }
'''
deck={"v":5,"createdOnFiles":{"v":1,"at":"2026-12-12T12:52:36Z"},"lists":"css","format":{"v":1,"shared":["project/deck.css"]},
"title":"Societas: owning equipment together","order":order,"cover":"cover",
"sections":{"idea":{"description":"Why a group would own equipment together, and what it has to settle.","start":"cover"},
"protocol":{"description":"Shares, custody, units, running costs, and deciding by letter.","start":"protocol"},
"contracts":{"description":"The contracts and who can change them.","start":"contracts"},
"sepolia":{"description":"Every transaction of the Sepolia test run, in order, and where it ended.","start":"sepolia"}},
"faces":{"caprasimo":{"family":"Caprasimo","href":"https://fonts.googleapis.com/css2?family=Caprasimo&display=swap"},
"figtree":{"family":"Figtree","href":"https://fonts.googleapis.com/css2?family=Figtree:wght@400..700&display=swap"}},"designSystems":[]}
json.dump(deck,open(R+'/deck.json','w'),indent=1,ensure_ascii=False)
open(R+'/deck.css','w').write(css)
for k,v in S.items():open(f'{R}/slides/{k}.html','w').write(v)
print(len(order),order)
