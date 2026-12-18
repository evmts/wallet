// Estimates for this project's deployment-funded CI only. Never initiate a payment.
export function estimate(platform, elapsedMs) {
  if (!Number.isSafeInteger(elapsedMs) || elapsedMs < 0)
    throw Error("Invalid CI measurement")
  if (platform === "darwin") return { platform, elapsedMs, billedMicroUsd: 0 }
  if (platform !== "linux") throw Error("Unsupported CI platform")
  const hourlyMicroUsd = 300_000
  const listMicroUsd = Number((BigInt(elapsedMs) * BigInt(hourlyMicroUsd) + 3599999n) / 3600000n)
  return { platform, elapsedMs, hourlyMicroUsd, listMicroUsd, billedMicroUsd: 0 }
}
