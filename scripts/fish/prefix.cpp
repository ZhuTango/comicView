// Precompute KV for the macOS reference conversations, without shipping raw WAVs.
#include "../../ComicView/Fish.cpp"
#include <fstream>
#include <string>

int main() {
    auto model=static_cast<Model*>(fish_open("Vendor/FishMac/fish.bin"));
    if(!model)return 1;
    for (std::string name : {"Serena", "Uncle_Fu"}) {
        model->pos=0;
        std::ifstream anchor("scripts/fish/"+name+".prompt",std::ios::binary);
        int32_t row[9];
        while(anchor.read(reinterpret_cast<char*>(row),sizeof(row))) {
            if(model->input(row[0],row[0]>=Semantic ? row+1 : nullptr))return 2;
        }
        if(!anchor.eof() || anchor.gcount() || !model->pos)return 3;
        std::ofstream out("Vendor/FishMac/"+name+".bin",std::ios::binary);
        for(auto& layer:model->slowLayers)
            out.write(reinterpret_cast<char*>(layer.cache.data()),model->pos*256*sizeof(float));
        if(!out.good())return 4;
    }
    fish_close(model);
}
