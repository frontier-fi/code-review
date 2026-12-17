import fs from 'fs'
import path from 'path'
import { Address } from 'viem'
import { SecurityCheckResults } from '../../src/checks'
import { template } from '../../src/utils/template'
import {
    buildRateProviderWarnings,
    extractIssueWarnings,
    ISSUE_MARKET_RATE_LABEL,
    ISSUE_NON_MONOTONIC_LABEL,
} from '../../src/utils/warnings'

const addr = (n: number) => `0x${n.toString(16).padStart(40, '0')}` as Address

function baseResults(): SecurityCheckResults {
    return {
        admin: { ok: true, value: { contracts: [], highestRisk: 'None' } },
        oracle: { ok: true, value: { feeds: [], l2RequiresSequencerCheck: false } },
        spot: {
            ok: true,
            value: {
                pools: [],
                twapUsageFound: false,
                balancerReentrancyGuardFound: false,
                curveReentrancyGuardFound: false,
            },
        },
        hygiene: { ok: true, value: { unverified: [] } },
        tokens: [],
    }
}

describe('buildRateProviderWarnings', () => {
    it('returns an empty array when no flags or findings are present', () => {
        expect(buildRateProviderWarnings()).toEqual([])
        expect(buildRateProviderWarnings({}, baseResults())).toEqual([])
    })

    it('includes non-monotonic when flagged', () => {
        expect(buildRateProviderWarnings({ isNonMonotonic: true })).toEqual(['non-monotonic'])
        expect(buildRateProviderWarnings({ isNonMonotonic: true }, baseResults())).toEqual(['non-monotonic'])
    })

    it('combines market-rate and non-monotonic without duplicating oracle warnings', () => {
        const checks = baseResults()
        checks.oracle = {
            ok: true,
            value: {
                feeds: [{ address: addr(1), name: 'Feed', type: 'Chainlink-compatible' }],
                l2RequiresSequencerCheck: false,
            },
        }

        expect(buildRateProviderWarnings({ isMarketRate: true, isNonMonotonic: true }, checks)).toEqual([
            'market-rate',
            'non-monotonic',
        ])
    })

    it('preserves canonical order with donation and eoaUpgradeable findings', () => {
        const checks = baseResults()
        checks.oracle = {
            ok: true,
            value: {
                feeds: [{ address: addr(1), name: 'Feed', type: 'Chainlink-compatible' }],
                l2RequiresSequencerCheck: false,
            },
        }
        checks.donation = {
            ok: true,
            value: {
                findings: [{ kind: 'token', holder: addr(2), baseRate: 10n ** 18n, donatedRate: 2n * 10n ** 18n }],
                slotsTested: 1,
                slotsSkipped: 0,
            },
        }
        checks.admin = {
            ok: true,
            value: {
                contracts: [
                    {
                        address: addr(3),
                        name: 'Proxy',
                        isProxy: true,
                        roles: [{ role: 'owner', controller: { address: addr(4), kind: 'EOA' }, risk: 'High' }],
                        privilegedFunctions: [],
                        notes: [],
                    },
                ],
                highestRisk: 'High',
            },
        }

        expect(buildRateProviderWarnings({ isNonMonotonic: true }, checks)).toEqual([
            'market-rate',
            'non-monotonic',
            'donation',
            'eoaUpgradeable',
        ])
    })
})

describe('extractIssueWarnings', () => {
    it('extracts market-rate and non-monotonic selections from issue checkboxes', () => {
        expect(extractIssueWarnings([])).toEqual({ isMarketRate: false, isNonMonotonic: false })
        expect(extractIssueWarnings([ISSUE_MARKET_RATE_LABEL])).toEqual({
            isMarketRate: true,
            isNonMonotonic: false,
        })
        expect(extractIssueWarnings([ISSUE_NON_MONOTONIC_LABEL])).toEqual({
            isMarketRate: false,
            isNonMonotonic: true,
        })
        expect(extractIssueWarnings([ISSUE_MARKET_RATE_LABEL, ISSUE_NON_MONOTONIC_LABEL])).toEqual({
            isMarketRate: true,
            isNonMonotonic: true,
        })
    })

    it('parses test/utils/issueString.json fixture cleanly', () => {
        const fixturePath = path.resolve(__dirname, '../utils/issueString.json')
        const issueFixture = JSON.parse(fs.readFileSync(fixturePath, 'utf8')) as {
            additional_contract_information: { selected: string[] }
        }
        expect(extractIssueWarnings(issueFixture.additional_contract_information.selected)).toEqual({
            isMarketRate: false,
            isNonMonotonic: false,
        })
    })
})

describe('review and issue templates', () => {
    it('includes the {{isNonMonotonic}} placeholder in the review template', () => {
        expect(template).toContain('{{isNonMonotonic}}')
    })

    it('keeps GitHub issue templates in sync with parser labels', () => {
        const root = path.resolve(__dirname, '../..')
        const automated = fs.readFileSync(
            path.join(root, '.github/ISSUE_TEMPLATE/automated-review-request.yml'),
            'utf8',
        )
        const manual = fs.readFileSync(path.join(root, '.github/ISSUE_TEMPLATE/review-request.yml'), 'utf8')

        expect(automated).toContain(ISSUE_MARKET_RATE_LABEL)
        expect(automated).toContain(ISSUE_NON_MONOTONIC_LABEL)
        expect(manual).toContain(ISSUE_NON_MONOTONIC_LABEL)
    })
})
