return {
  {
    "folke/snacks.nvim",
    opts = {

      picker = {
        sources = {
          explorer = {
            -- Keep the explorer open after jumping/opening a file
            jump = { close = false },
            -- show hidden files in the explorer
            hidden = true,
            -- show git-ignored files in the explorer
            ignored = true,
          },
        },
      },
      dashboard = {
        preset = {
          header = [[
                                                                       
                                                                     
       ████ ██████           █████      ██                     
      ███████████             █████                             
      █████████ ███████████████████ ███   ███████████   
     █████████  ███    █████████████ █████ ██████████████   
    █████████ ██████████ █████████ █████ █████ ████ █████   
  ███████████ ███    ███ █████████ █████ █████ ████ █████  
 ██████  █████████████████████ ████ █████ █████ ████ ██████ 
	                                                                       
          ]],
        },
      },
    },
  },
}
