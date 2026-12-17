import { hasDonationRisk, hasEoaUpgradeable, hasOracle, SecurityCheckResults } from '../checks'

export const MARKET_RATE_WARNING = 'market-rate'
export const NON_MONOTONIC_WARNING = 'non-monotonic'
export const DONATION_WARNING = 'donation'
export const EOA_UPGRADEABLE_WARNING = 'eoaUpgradeable'

export const ISSUE_MARKET_RATE_LABEL = 'Is the rate provider reporting a value other than token yield?'
export const ISSUE_NON_MONOTONIC_LABEL =
    'Can the rate decrease over time (e.g., credit-backed vault, bad-debt/slashing risk, or non-monotonic NAV)?'

export type RateProviderWarnings = {
    isMarketRate?: boolean
    isNonMonotonic?: boolean
}

export function extractIssueWarnings(selected: readonly string[]): RateProviderWarnings {
    return {
        isMarketRate: selected.includes(ISSUE_MARKET_RATE_LABEL),
        isNonMonotonic: selected.includes(ISSUE_NON_MONOTONIC_LABEL),
    }
}

export function buildRateProviderWarnings(
    warnings?: RateProviderWarnings,
    securityChecks?: SecurityCheckResults,
): string[] {
    const isMarketRate = Boolean(warnings?.isMarketRate) || (securityChecks ? hasOracle(securityChecks) : false)
    const isNonMonotonic = Boolean(warnings?.isNonMonotonic)
    const isDonationSusceptible = securityChecks ? hasDonationRisk(securityChecks) : false
    const isEoaUpgradeable = securityChecks ? hasEoaUpgradeable(securityChecks) : false

    return [
        ...(isMarketRate ? [MARKET_RATE_WARNING] : []),
        ...(isNonMonotonic ? [NON_MONOTONIC_WARNING] : []),
        ...(isDonationSusceptible ? [DONATION_WARNING] : []),
        ...(isEoaUpgradeable ? [EOA_UPGRADEABLE_WARNING] : []),
    ]
}
