const { spawnSync } = require('child_process')
const fs = require('fs')
const path = require('path')

const repoRoot = path.resolve(__dirname, '..')
const foundryRoot = path.join(repoRoot, 'erc4626-tests')
const testRoot = path.join(foundryRoot, 'test')

try {
    require('dotenv').config({ path: path.join(repoRoot, '.env') })
} catch {
    // Allow running in CI without installing npm dependencies when env vars are already set.
}

const CHAINS = {
    mainnet: { envVar: 'MAINNET_RPC_URL', drpcSlug: 'ethereum' },
    base: { envVar: 'BASE_RPC_URL', drpcSlug: 'base' },
    monad: { envVar: 'MONAD_RPC_URL', drpcSlug: 'monad' },
    sepolia: { envVar: 'SEPOLIA_RPC_URL', drpcSlug: 'sepolia' },
}

function resolveRpcUrl(chain) {
    const cfg = CHAINS[chain]
    if (!cfg) {
        console.error(`Unsupported chain "${chain}". Supported: ${Object.keys(CHAINS).join(', ')}`)
        process.exit(1)
    }
    if (process.env[cfg.envVar]) {
        return process.env[cfg.envVar]
    }
    if (process.env.DRPC_API_KEY) {
        return `https://lb.drpc.live/${cfg.drpcSlug}/${process.env.DRPC_API_KEY}`
    }
    console.error(`Missing RPC config for ${chain}: set DRPC_API_KEY or ${cfg.envVar} in .env`)
    process.exit(1)
}

function getFlagValue(args, flags) {
    for (let i = 0; i < args.length; i++) {
        const arg = args[i]
        for (const flag of flags) {
            if (arg === flag && i + 1 < args.length) return args[i + 1]
            if (arg.startsWith(`${flag}=`)) return arg.slice(flag.length + 1)
        }
    }
    return undefined
}

function listChainTestFiles() {
    const byChain = {}
    for (const chain of Object.keys(CHAINS)) {
        const dir = path.join(testRoot, chain)
        if (!fs.existsSync(dir)) continue
        const files = fs.readdirSync(dir).filter((f) => f.endsWith('.t.sol'))
        if (files.length > 0) {
            byChain[chain] = files.map((f) => path.join(dir, f))
        }
    }
    return byChain
}

function runForge(extraArgs) {
    const args = ['test', '--root', foundryRoot, ...extraArgs]
    const result = spawnSync('forge', args, { stdio: 'inherit', env: process.env })
    if (result.error) {
        console.error(`Failed to execute forge: ${result.error.message}`)
        process.exit(1)
    }
    if (result.status !== 0) {
        process.exit(result.status ?? 1)
    }
}

if (!fs.existsSync(path.join(foundryRoot, 'dependencies'))) {
    console.error('Solidity dependencies missing. Run `npm run setup:erc4626` first.')
    process.exit(1)
}

const userArgs = process.argv.slice(2)
const hasExplicitRpc =
    getFlagValue(userArgs, ['--rpc-url', '-f', '--fork-url']) !== undefined

if (hasExplicitRpc) {
    runForge(userArgs)
    process.exit(0)
}

const matchPath = getFlagValue(userArgs, ['--match-path', '--mp'])
if (matchPath) {
    const chainMatch = matchPath.match(/(?:^|\/)test\/([a-z]+)\//)
    if (chainMatch && CHAINS[chainMatch[1]]) {
        runForge(['--rpc-url', resolveRpcUrl(chainMatch[1]), ...userArgs])
        process.exit(0)
    }
}

const byChain = listChainTestFiles()
const matchContract = getFlagValue(userArgs, ['--match-contract', '--mc'])
let targetChains = Object.keys(byChain)

if (matchContract) {
    const re = new RegExp(matchContract)
    targetChains = targetChains.filter((chain) =>
        byChain[chain].some((file) => {
            const src = fs.readFileSync(file, 'utf8')
            const contracts = [...src.matchAll(/\bcontract\s+([A-Za-z0-9_]+)/g)].map((m) => m[1])
            return contracts.some((name) => re.test(name))
        }),
    )
    if (targetChains.length === 0) {
        console.error(`No ERC4626 test contracts matched "${matchContract}".`)
        process.exit(1)
    }
}

for (const chain of targetChains) {
    const chainArgs = ['--rpc-url', resolveRpcUrl(chain)]
    if (!matchPath) {
        chainArgs.push('--match-path', `test/${chain}/*`)
    }
    runForge([...chainArgs, ...userArgs])
}
