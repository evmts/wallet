import assert from "node:assert/strict"

export function render({ title, accent, hosted }) {
  const label = (value) => {
    assert(typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9 .-]{0,13}$/.test(value))
    return JSON.stringify(value)
  }
  assert(typeof accent === "string" && /^[a-f0-9]{6}$/.test(accent))
  assert(Array.isArray(hosted) && hosted.length > 0 && hosted.length <= 4)
  const links = hosted.map(({ name, url }) => {
    assert(typeof url === "string" && /^https:\/\/[a-z0-9.-]+\/[a-zA-Z0-9/_.-]*$/.test(url))
    assert.equal(new URL(url).href, url)
    return '    .{ .name = ' + label(name) + ', .url = ' + JSON.stringify(url) + ' },'
  })
  return [
    "// Generated from products/default.json by Smithers.",
    "pub const title = " + label(title) + ";",
    "pub const accent = 0x" + accent + ";",
    "pub const External = struct { name: []const u8, url: []const u8 };",
    "pub const web = [_]External{",
    ...links,
    "};",
    "",
  ].join("\n")
}
