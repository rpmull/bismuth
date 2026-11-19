-- Bismuth for Neovim (0.10+): filetype, indentation and the bils language
-- server. Copy to ~/.config/nvim/plugin/bismuth.lua, or require it from your
-- init.lua.

vim.filetype.add({ extension = { bi = "bismuth" } })

vim.api.nvim_create_autocmd("FileType", {
  pattern = "bismuth",
  callback = function(args)
    vim.bo[args.buf].commentstring = "// %s"
    vim.bo[args.buf].shiftwidth = 4
    vim.bo[args.buf].expandtab = true
    vim.bo[args.buf].cindent = true
    -- C syntax is a close enough fallback until the server's semantic tokens
    -- arrive (strings, comments, numbers, braces)
    if vim.bo[args.buf].syntax == "" then
      vim.bo[args.buf].syntax = "c"
    end
    local root = vim.fs.root(args.buf, { ".git" }) or vim.fs.dirname(vim.api.nvim_buf_get_name(args.buf))
    vim.lsp.start({
      name = "bils",
      cmd = { "bils" },
      root_dir = root,
      init_options = { lint = true },
    }, { bufnr = args.buf })
  end,
})
