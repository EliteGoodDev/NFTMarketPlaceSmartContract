// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import "@openzeppelin/contracts-upgradeable/security/ReentrancyGuardUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/math/MathUpgradeable.sol";
import "@openzeppelin/contracts/interfaces/IERC2981.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";

contract NFTMarketplace is 
    Initializable,
    ReentrancyGuardUpgradeable,
    OwnableUpgradeable,
    UUPSUpgradeable 
{
    // State variables
    IERC721 public nftCollection;
    uint256 public platformFee; // 2.5% fee (based on 10000)
    
    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address _nftCollection,address _owner) public initializer {
        require(_nftCollection != address(0), "Invalid NFT collection address");
        nftCollection = IERC721(_nftCollection);
        platformFee = 250; // 2.5% fee (based on 10000)
        
        __ReentrancyGuard_init();
        __Ownable_init(_owner);
        __UUPSUpgradeable_init();
    }

    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}
    
    struct Listing {
        address seller;
        uint256 price;
        bool isActive;
    }
    
    // Mapping from token ID to Listing
    mapping(uint256 => Listing) public listings;
    
    // Add new struct for Offer
    struct Offer {
        address offerer;
        uint256 amount;
        uint256 expirationTime;
        bool isActive;
    }
    
    // Mapping from token ID to offerer address to Offer
    mapping(uint256 => mapping(address => Offer)) public offers;
    
    // Events
    event NFTListed(uint256 indexed tokenId, address indexed seller, uint256 price);
    event NFTSold(uint256 indexed tokenId, address indexed seller, address indexed buyer, uint256 price);
    event NFTUnlisted(uint256 indexed tokenId, address indexed seller);
    event PlatformFeeUpdated(uint256 newFee);
    event OfferCreated(uint256 indexed tokenId, address indexed offerer, uint256 amount, uint256 expirationTime);
    event OfferCanceled(uint256 indexed tokenId, address indexed offerer);
    event OfferAccepted(uint256 indexed tokenId, address indexed offerer, address indexed seller, uint256 amount);
    
    // List NFT for sale
    function listNFT(uint256 tokenId, uint256 price) external {
        require(price > 0, "Price must be greater than zero");
        require(nftCollection.ownerOf(tokenId) == msg.sender, "Not the owner");
        require(nftCollection.getApproved(tokenId) == address(this), "NFT not approved");
        
        listings[tokenId] = Listing({
            seller: msg.sender,
            price: price,
            isActive: true
        });
        
        emit NFTListed(tokenId, msg.sender, price);
    }

    // Update listing price
    function updateListingPrice(uint256 tokenId, uint256 newPrice) external {
        require(newPrice > 0, "Price must be greater than zero");
        Listing storage listing = listings[tokenId];
        require(listing.isActive, "NFT not listed for sale");
        require(listing.seller == msg.sender, "Not the seller");
        
        listing.price = newPrice;
        emit NFTListed(tokenId, msg.sender, newPrice);
    }

    // Cancel listing
    function cancelListing(uint256 tokenId) external {
        Listing memory listing = listings[tokenId];
        require(listing.isActive, "NFT not listed for sale");
        require(listing.seller == msg.sender, "Not the seller");
        
        delete listings[tokenId];
        
        emit NFTUnlisted(tokenId, msg.sender);
    }

    // Make an offer for an NFT
    function makeOffer(uint256 tokenId, uint256 expirationTime) external payable {
        require(msg.value > 0, "Offer amount must be greater than zero");
        require(expirationTime > block.timestamp, "Expiration must be in the future");
        require(nftCollection.ownerOf(tokenId) != msg.sender, "Cannot make offer on your own NFT");
        
        // If there's an existing offer from this address, refund it first
        Offer memory existingOffer = offers[tokenId][msg.sender];
        if (existingOffer.isActive) {
            (bool refundSuccess, ) = payable(msg.sender).call{value: existingOffer.amount}("");
            require(refundSuccess, "Failed to refund existing offer");
        }
        
        offers[tokenId][msg.sender] = Offer({
            offerer: msg.sender,
            amount: msg.value,
            expirationTime: expirationTime,
            isActive: true
        });
        
        emit OfferCreated(tokenId, msg.sender, msg.value, expirationTime);
    }

    // Cancel an offer
    function cancelOffer(uint256 tokenId) external {
        Offer memory offer = offers[tokenId][msg.sender];
        require(offer.isActive, "No active offer found");
        require(offer.offerer == msg.sender, "Not the offerer");
        
        delete offers[tokenId][msg.sender];
        (bool success, ) = payable(msg.sender).call{value: offer.amount}("");
        require(success, "Failed to refund offer amount");
        emit OfferCanceled(tokenId, msg.sender);
    }

    // Buy NFT
    function buyNFT(uint256 tokenId) external payable nonReentrant {
        Listing memory listing = listings[tokenId];
        require(listing.isActive, "NFT not listed for sale");
        require(msg.value >= listing.price, "Insufficient payment");
        
        // Calculate platform fee
        uint256 platformFeeAmount = (listing.price * platformFee) / 10000;
        
        // Calculate royalty fee
        (address royaltyReceiver, uint256 royaltyAmount) = IERC2981(address(nftCollection))
            .royaltyInfo(tokenId, listing.price);
            
        // Calculate seller amount after fees
        uint256 sellerAmount = listing.price - platformFeeAmount - royaltyAmount;
        
        // Transfer NFT to buyer
        nftCollection.transferFrom(listing.seller, msg.sender, tokenId);
        
        // Transfer platform fee
        (bool feeSuccess, ) = payable(owner()).call{value: platformFeeAmount}("");
        require(feeSuccess, "Fee transfer failed");
        
        // Transfer royalty
        if (royaltyAmount > 0) {
            (bool royaltySuccess, ) = payable(royaltyReceiver).call{value: royaltyAmount}("");
            require(royaltySuccess, "Royalty transfer failed");
        }
        
        // Transfer remaining amount to seller
        (bool sellerSuccess, ) = payable(listing.seller).call{value: sellerAmount}("");
        require(sellerSuccess, "Seller transfer failed");
        
        // Refund excess payment
        if (msg.value > listing.price) {
            (bool refundSuccess, ) = payable(msg.sender).call{value: msg.value - listing.price}("");
            require(refundSuccess, "Refund transfer failed");
        }

        // If there's an existing offer from this address, refund it first
        Offer memory existingOffer = offers[tokenId][msg.sender];
        if (existingOffer.isActive) {
            (bool refundSuccess, ) = payable(msg.sender).call{value: existingOffer.amount}("");
            require(refundSuccess, "Failed to refund existing offer");
        }
        // Remove listing
        delete listings[tokenId];
        delete offers[tokenId][msg.sender];
        emit NFTSold(tokenId, listing.seller, msg.sender, listing.price);
    }
    
    // Accept an offer
    function acceptOffer(uint256 tokenId, address offerer) external nonReentrant {
        require(nftCollection.ownerOf(tokenId) == msg.sender, "Not the token owner");
        require(nftCollection.getApproved(tokenId) == address(this), "NFT not approved");
        
        Offer memory offer = offers[tokenId][offerer];
        require(offer.isActive, "No active offer found");
        require(block.timestamp <= offer.expirationTime, "Offer expired");
        
        // Calculate fees
        uint256 platformFeeAmount = (offer.amount * platformFee) / 10000;
        
        // Calculate royalty
        (address royaltyReceiver, uint256 royaltyAmount) = IERC2981(address(nftCollection))
            .royaltyInfo(tokenId, offer.amount);
            
        // Calculate seller amount
        uint256 sellerAmount = offer.amount - platformFeeAmount - royaltyAmount;
        
        // Transfer NFT to buyer
        nftCollection.transferFrom(msg.sender, offer.offerer, tokenId);
        
        // Transfer platform fee
        (bool feeSuccess, ) = payable(owner()).call{value: platformFeeAmount}("");
        require(feeSuccess, "Fee transfer failed");
        
        // Transfer royalty
        if (royaltyAmount > 0) {
            (bool royaltySuccess, ) = payable(royaltyReceiver).call{value: royaltyAmount}("");
            require(royaltySuccess, "Royalty transfer failed");
        }
        
        // Transfer remaining amount to seller
        (bool sellerSuccess, ) = payable(msg.sender).call{value: sellerAmount}("");
        require(sellerSuccess, "Seller transfer failed");
        
        // Remove offer
        delete offers[tokenId][offerer];
        delete listings[tokenId];
        
        emit OfferAccepted(tokenId, offerer, msg.sender, offer.amount);
    }
    
    // Update platform fee (only owner)
    function updatePlatformFee(uint256 newFee) external onlyOwner {
        require(newFee <= 1000, "Fee too high"); // Max 10%
        platformFee = newFee;
        emit PlatformFeeUpdated(newFee);
    }
    
    // View functions
    function getListing(uint256 tokenId) external view returns (Listing memory) {
        return listings[tokenId];
    }
    
    // View function to get offer details
    function getOffer(uint256 tokenId, address offerer) external view returns (Offer memory) {
        return offers[tokenId][offerer];
    }
} 