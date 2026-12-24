import config from "@coderbyheart/oxlint-config"
import { defineConfig } from "oxlint"

export default defineConfig({
  extends: [config],
  options: {
    typeAware: true,
  },
  ignorePatterns: ["build/*", ".godot/*", "web/*", "serverless/cdk.out/*"],
  overrides: [
    {
      files: ["serverless/**/*.ts"],
      rules: {
        // style rules the existing codebase does not follow (yet) —
        // adopted incrementally, kept out of this refactor
        "prefer-arrow/prefer-arrow-functions": "off",
        "typescript/consistent-type-definitions": "off",
        "typescript/consistent-type-imports": "off",
        "typescript/strict-boolean-expressions": "off",
        "typescript/restrict-template-expressions": "off",
        "typescript/no-unsafe-assignment": "off",
        "typescript/no-unsafe-argument": "off",
        "typescript/no-base-to-string": "off",
        "typescript/promise-function-async": "off",
      },
    },
  ],
})
