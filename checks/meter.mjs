// Estimates for this project's deployment-funded CI only. Never initiate a payment.
export function estimate(platform, elapsedMs) {
  const hourlyMicroUsd = { darwin: 8_000_000, linux: 300_000 }[platform]
  if (!Number.isSafeInteger(hourlyMicroUsd) || !Number.isSafeInteger(elapsedMs) || elapsedMs < 0)
    throw Error("Invalid CI measurement")
  const listMicroUsd = Number((BigInt(elapsedMs) * BigInt(hourlyMicroUsd) + 3599999n) / 3600000n)
  return { platform, elapsedMs, hourlyMicroUsd, listMicroUsd, billedMicroUsd: 0 }
}
