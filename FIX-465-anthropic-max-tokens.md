# Fix for Issue #465: Anthropic models fail with `max_tokens: Field required`

## Problem

When using Foundry-deployed Anthropic models (Claude Opus 4.7, 4.8) via the VS Code Copilot model selection, requests fail with:

```
400 {"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: Field required"}}
```

Claude Opus 4.6 works because the Anthropic API has a server-side default for that model version; newer models require `max_tokens` explicitly.

## Root Cause

Two bugs in `dist/extension.js`:

### Bug 1: `AnthropicModel.chat()` and `chatStream()` pass `undefined` max_tokens

The Anthropic Messages API **requires** `max_tokens`. The `AnthropicModel` class passes it directly from the caller:

```javascript
await a.messages.create({
    model: this.getModelName(),
    max_tokens: t.max_tokens,  // ← undefined when called from Copilot
    ...
})
```

### Bug 2: `provideLanguageModelResponse()` never sets a concrete `max_tokens`

The Copilot integration path sets parameters from `parameterSchema` defaults:

```javascript
case "max_tokens":
    v.max_tokens = void 0 !== e.default && null !== e.default 
        ? Number(e.default) 
        : void 0;  // ← always void 0, because default.yaml has default: null
```

Since `default.yaml` defines `max_tokens` with `default: null`, the value is always `undefined`.  
The Anthropic API then rejects the request because `max_tokens` is missing from the JSON body.

## Fix Applied

### Fix 1: `AnthropicModel` fallback (in `chat()` and `chatStream()`)

```diff
- max_tokens: t.max_tokens,
+ max_tokens: t.max_tokens || (this.parameterSchema?.enabled?.find(e => "max_tokens" === e.name)?.max ?? 4096),
```

When `max_tokens` is not provided by the caller, use the model's `maxOutputTokens` from the catalog (stored as `max` in parameterSchema). Falls back to 4096 if that's also missing.

### Fix 2: `provideLanguageModelResponse` fallback

```diff
- v.max_tokens = void 0 !== e.default && null !== e.default ? Number(e.default) : void 0;
+ v.max_tokens = void 0 !== e.default && null !== e.default 
+     ? Number(e.default) 
+     : (void 0 !== e.max && null !== e.max ? Number(e.max) : void 0);
```

When the default is null, use the `max` value from parameterSchema (derived from `maxOutputTokens` in the Foundry catalog).

## How to Apply

The fix is in the bundled extension at:
```
~/.vscode/extensions/ms-windows-ai-studio.windows-ai-studio-1.4.3-win32-x64/dist/extension.js
```

String replacements (PowerShell):
```powershell
$ep = "$env:USERPROFILE\.vscode\extensions\ms-windows-ai-studio.windows-ai-studio-1.4.3-win32-x64\dist\extension.js"
Copy-Item $ep "$ep.bak" -Force

$c = [IO.File]::ReadAllText($ep)

# Fix 1: AnthropicModel always sends max_tokens
$c = $c.Replace(
    'max_tokens:t.max_tokens,temperature:this.parameterSchema',
    'max_tokens:t.max_tokens||(this.parameterSchema?.enabled?.find(e=>"max_tokens"===e.name)?.max??4096),temperature:this.parameterSchema'
)

# Fix 2: Copilot path uses parameterSchema max as fallback
$c = $c.Replace(
    'case"max_tokens":v.max_tokens=void 0!==e.default&&null!==e.default?Number(e.default):void 0;break',
    'case"max_tokens":v.max_tokens=void 0!==e.default&&null!==e.default?Number(e.default):(void 0!==e.max&&null!==e.max?Number(e.max):void 0);break'
)

[IO.File]::WriteAllText($ep, $c)
```

## Suggested Source-Level Fix for Maintainers

In the TypeScript source (not in this repo), the proper fix would be:

1. **`AnthropicModel.ts`** — In `chat()` and `chatStream()`, ensure `max_tokens` always has a value:
   ```typescript
   max_tokens: params.max_tokens ?? this.getMaxTokensFallback(),
   ```
   Where `getMaxTokensFallback()` reads `parameterSchema.enabled.find(p => p.name === "max_tokens")?.max ?? 4096`.

2. **`provideLanguageModelResponse` (in the model API module)** — When building params from parameterSchema defaults, use `max` as fallback:
   ```typescript
   case "max_tokens":
       v.max_tokens = param.default != null ? Number(param.default) : (param.max != null ? Number(param.max) : undefined);
       break;
   ```

3. **Alternatively in `default.yaml`** — Set a non-null default for `max_tokens`:
   ```yaml
   - name: "max_tokens"
     default: 4096
   ```
   (But this affects all models, which may not be desirable.)

## Files Modified

- `dist/extension.js` — 2 string replacements (backup at `extension.js.bak`)

## Testing

Restart VS Code after applying the fix, then test with Claude Opus 4.7/4.8 via Copilot model selection.
